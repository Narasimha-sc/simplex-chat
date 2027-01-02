package chat.simplex.common.views.chat.item

import SectionBottomSpacer
import SectionItemView
import SectionItemViewSpaceBetween
import SectionTextFooter
import SectionView
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import chat.simplex.common.model.*
import chat.simplex.common.model.ChatController.appPrefs
import chat.simplex.common.platform.ColumnWithScrollBar
import chat.simplex.common.platform.inputStream
import chat.simplex.common.platform.rememberFileChooserMultipleLauncher
import chat.simplex.common.platform.translationEngine
import chat.simplex.common.views.chat.ItemTranslationHandle
import chat.simplex.common.views.helpers.*
import chat.simplex.common.views.usersettings.uiLanguages
import chat.simplex.res.*
import dev.icerock.moko.resources.compose.stringResource
import kotlinx.coroutines.Job
import java.util.Locale

suspend fun translateChatItem(translations: MutableState<Map<Long, ItemTranslation>>, item: ChatItem, source: TranslationLanguage?) {
  val engine = translationEngine ?: return
  val mc = item.content.msgContent ?: return
  translations.value += item.id to ItemTranslation.InProgress
  val target = translationTarget(uiLanguages.map { it.first }, Locale.getDefault(), translationPacks)
  val result = translateMessage(engine, translationPacks, mc.text, item.formattedText, item.markdownBlocks, target, source)
  if (translations.value[item.id] !== ItemTranslation.InProgress) return
  translations.value -= item.id
  val translateFrom: (TranslationLanguage) -> Unit = { from -> withLongRunningApi { translateChatItem(translations, item, from) } }
  when (result) {
    is TranslationResult.Translated -> translations.value += item.id to result.translation
    is TranslationResult.AlreadyInTarget ->
      showTranslateFromAlert(String.format(generalGetString(MR.strings.translation_already_in_language), result.language.displayName()), translateFrom)
    is TranslationResult.SourceUndetected -> showSourceLanguages(result.candidates, translateFrom)
    is TranslationResult.SourceUnsupported ->
      showTranslateFromAlert(String.format(generalGetString(MR.strings.translation_language_unavailable), result.detected.displayName()), translateFrom)
    is TranslationResult.PacksMissing -> showPacksMissing(engine, result) { translateFrom(result.source) }
    is TranslationResult.Failed ->
      AlertManager.shared.showAlertMsg(
        generalGetString(MR.strings.translation_failed),
        generalGetString(
          when (result.error) {
            TranslationError.TooLong -> MR.strings.translation_error_too_long
            TranslationError.TimedOut -> MR.strings.translation_error_timed_out
            TranslationError.EngineCrashed, TranslationError.EngineFailed -> MR.strings.translation_error_engine
          }
        )
      )
  }
}

@Composable
private fun AlertButton(text: String, click: () -> Unit) {
  SectionItemView(click) {
    Text(text, Modifier.fillMaxWidth(), textAlign = TextAlign.Center, color = MaterialTheme.colors.primary)
  }
}

private fun showActionAlert(title: String, text: String?, action: String, onAction: () -> Unit) {
  AlertManager.shared.showAlertDialogButtonsColumn(title, text) {
    Column {
      AlertButton(action) {
        AlertManager.shared.hideAlert()
        onAction()
      }
      AlertButton(stringResource(MR.strings.cancel_verb)) { AlertManager.shared.hideAlert() }
    }
  }
}

private fun showTranslateFromAlert(title: String, translateFrom: (TranslationLanguage) -> Unit) {
  showActionAlert(title, null, generalGetString(MR.strings.translate_from)) { showSourceLanguages(emptyList(), translateFrom) }
}

fun showSourceLanguages(candidates: List<TranslationLanguage>, translateFrom: (TranslationLanguage) -> Unit) {
  val installed = TranslationPackStore.installedPacks().map { it.from }
  val first = (candidates + installed).distinct()
  val languages = first + TranslationPackStore.sources.filterNot(first::contains).sortedBy { it.displayName() }
  AlertManager.shared.showAlertDialogButtonsColumn(generalGetString(MR.strings.translate_from)) {
    Column(Modifier.heightIn(max = 360.dp).verticalScroll(rememberScrollState())) {
      languages.forEach { language ->
        AlertButton(language.displayName()) {
          AlertManager.shared.hideAlert()
          translateFrom(language)
        }
      }
    }
  }
}

private fun packName(pack: LanguagePack): String = "${pack.from.displayName()} → ${pack.to.displayName()}"

private fun showPacksMissing(engine: TranslationEngine, missing: TranslationResult.PacksMissing, installed: () -> Unit) {
  val packs = missing.packs.joinToString("\n") { "${packName(it)} (${formatBytes(it.size)})" }
  val notice = generalGetString(if (appPrefs.networkUseSocksProxy.get()) MR.strings.language_pack_download_via_proxy else MR.strings.language_pack_download_direct)
  showActionAlert(generalGetString(MR.strings.language_pack_needed), "$packs\n\n$notice", generalGetString(MR.strings.download_file)) {
    downloadPacks(engine, missing.packs, installed)
  }
}

fun downloadPacks(engine: TranslationEngine, packs: List<LanguagePack>, installed: () -> Unit) {
  val total = packs.sumOf { it.size }
  val received = mutableStateOf(0L)
  var job: Job? = null
  AlertManager.shared.showAlertDialogButtonsColumn(generalGetString(MR.strings.language_pack_downloading), dismissible = false) {
    Column {
      LinearProgressIndicator(received.value.toFloat() / total, Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 12.dp))
      Text("${formatBytes(received.value)} / ${formatBytes(total)}", Modifier.fillMaxWidth(), textAlign = TextAlign.Center, color = MaterialTheme.colors.secondary)
      AlertButton(stringResource(MR.strings.cancel_verb)) {
        job?.cancel()
        AlertManager.shared.hideAlert()
      }
    }
  }
  job = withLongRunningApi {
    var done = 0L
    var error: PackError? = null
    for (pack in packs) {
      error = TranslationPackStore.install(engine, pack) { received.value = done + it }
      if (error != null) break
      done += pack.size
    }
    AlertManager.shared.hideAlert()
    when (error) {
      null -> installed()
      else -> AlertManager.shared.showAlertMsg(
        generalGetString(MR.strings.language_pack_error),
        generalGetString(
          when (error) {
            PackError.InsufficientSpace -> MR.strings.language_pack_error_space
            PackError.ProxyUnavailable -> MR.strings.language_pack_error_proxy
            PackError.Corrupted -> MR.strings.language_pack_error_corrupted
            PackError.Network -> MR.strings.language_pack_error_network
          }
        )
      )
    }
  }
}

@Composable
fun LanguagePacksView() {
  val packs = remember { mutableStateOf(TranslationPackStore.installedPacks()) }
  ColumnWithScrollBar {
    AppBarTitle(stringResource(MR.strings.language_packs))
    SectionView {
      packs.value.forEach { pack ->
        SectionItemViewSpaceBetween({
          AlertManager.shared.showAlertDialog(
            title = generalGetString(MR.strings.language_pack_delete_question),
            text = packName(pack),
            confirmText = generalGetString(MR.strings.delete_verb),
            onConfirm = {
              TranslationPackStore.delete(pack)
              packs.value = TranslationPackStore.installedPacks()
            },
            destructive = true
          )
        }) {
          Text(packName(pack))
          Text(formatBytes(pack.files.sumOf { it.decompressedSize }), color = MaterialTheme.colors.secondary)
        }
      }
      if (packs.value.isEmpty()) {
        SectionItemView { Text(stringResource(MR.strings.language_packs_none), color = MaterialTheme.colors.secondary) }
      }
    }
    val importLauncher = rememberFileChooserMultipleLauncher { files ->
      val engine = translationEngine
      if (engine != null && files.isNotEmpty()) withLongRunningApi {
        val errors = files.mapNotNull { uri ->
          val input = uri.inputStream()
          if (input == null) PackError.Corrupted else TranslationPackStore.importFile(engine, input)
        }
        packs.value = TranslationPackStore.installedPacks()
        if (errors.isNotEmpty()) {
          AlertManager.shared.showAlertMsg(generalGetString(MR.strings.language_pack_error), generalGetString(MR.strings.language_pack_error_corrupted))
        }
      }
    }
    SectionView {
      SectionItemView({ withLongRunningApi { importLauncher.launch("*/*") } }) {
        Text(stringResource(MR.strings.language_pack_import_files), color = MaterialTheme.colors.primary)
      }
    }
    SectionTextFooter(stringResource(MR.strings.language_packs_footer))
    SectionBottomSpacer()
  }
}

@Composable
fun TranslationHeader(translation: ItemTranslationHandle, shown: ItemTranslation.Shown?) {
  val text = when {
    shown != null -> String.format(stringResource(MR.strings.translated_from), shown.source.displayName())
    translation.state.value === ItemTranslation.InProgress -> stringResource(MR.strings.translating)
    else -> return
  }
  Text(
    text,
    Modifier.padding(bottom = 2.dp).clickable(enabled = shown != null) {
      showSourceLanguages(emptyList()) { translation.translate(it) }
    },
    style = MaterialTheme.typography.caption,
    color = MaterialTheme.colors.secondary
  )
}
