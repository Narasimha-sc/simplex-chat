package chat.simplex.common.model

import chat.simplex.common.views.chat.item.isShortEmoji
import java.io.File
import java.util.Locale

@JvmInline
value class TranslationLanguage(val code: String) {
  fun displayName(locale: Locale = Locale.getDefault()): String =
    Locale.forLanguageTag(code).getDisplayLanguage(locale).ifEmpty { code }

  companion object {
    val english = TranslationLanguage("en")

    fun fromTag(languageTag: String): TranslationLanguage {
      val tag = languageTag.replace('_', '-')
      return TranslationLanguage(
        when (val language = tag.substringBefore('-').lowercase()) {
          "in" -> "id"
          "iw" -> "he"
          "no" -> "nb"
          "zh" -> if (tag.contains("Hant", ignoreCase = true) || tag.endsWith("-TW", ignoreCase = true) || tag.endsWith("-HK", ignoreCase = true)) "zh-Hant" else "zh"
          else -> language
        }
      )
    }
  }
}

enum class PackFileRole { Model, Vocab, SrcVocab, TrgVocab, Shortlist }

class PackFile(
  val role: PackFileRole,
  val name: String,
  val location: String,
  val size: Long,
  val sha256: String,
  val decompressedSize: Long,
  val decompressedSha256: String
)

class LanguagePack(val from: TranslationLanguage, val to: TranslationLanguage, val files: List<PackFile>) {
  val name: String get() = "${from.code}-${to.code}"
  val size: Long get() = files.sumOf { it.size }
}

interface TranslationPacks {
  fun pack(from: TranslationLanguage, to: TranslationLanguage): LanguagePack?
  fun installed(pack: LanguagePack): Boolean
}

fun translationTarget(uiLanguages: List<String>, locale: Locale, packs: TranslationPacks): TranslationLanguage {
  val language = TranslationLanguage.fromTag(locale.toLanguageTag())
  val shown = uiLanguages.any { TranslationLanguage.fromTag(it) == language }
  return if (shown && packs.pack(TranslationLanguage.english, language) != null) language else TranslationLanguage.english
}

fun translationRoute(source: TranslationLanguage, target: TranslationLanguage): List<Pair<TranslationLanguage, TranslationLanguage>> =
  when (TranslationLanguage.english) {
    source -> listOf(source to target)
    target -> listOf(source to target)
    else -> listOf(source to TranslationLanguage.english, TranslationLanguage.english to target)
  }

class DetectedLanguage(val language: TranslationLanguage, val reliable: Boolean)

sealed class TranslationError {
  object TooLong: TranslationError()
  object TimedOut: TranslationError()
  object EngineCrashed: TranslationError()
  object EngineFailed: TranslationError()
}

class TranslationException(val error: TranslationError): Exception()

interface TranslationEngine {
  suspend fun detect(text: String): DetectedLanguage?
  suspend fun translate(pack: LanguagePack, texts: List<String>): List<String>
  suspend fun decompress(compressed: File, to: File)
}

sealed class ItemTranslation {
  object InProgress: ItemTranslation()
  class Shown(val source: TranslationLanguage, val sourceText: String, val formattedText: List<FormattedText>): ItemTranslation() {
    val text: String get() = formattedText.joinToString("") { it.text }
  }
}

sealed class TranslationResult {
  class Translated(val translation: ItemTranslation.Shown): TranslationResult()
  class AlreadyInTarget(val language: TranslationLanguage): TranslationResult()
  class SourceUndetected(val candidates: List<TranslationLanguage>): TranslationResult()
  class SourceUnsupported(val detected: TranslationLanguage): TranslationResult()
  class PacksMissing(val source: TranslationLanguage, val packs: List<LanguagePack>): TranslationResult()
  class Failed(val error: TranslationError): TranslationResult()
}

const val MAX_TRANSLATED_CHARS = 16000

class TextRun(val segments: IntRange, val leading: String, val text: String, val trailing: String)

class TranslatableText(val segments: List<FormattedText>, val runs: List<TextRun>) {
  val translatable: Boolean get() = runs.isNotEmpty() && runs.sumOf { it.text.length } <= MAX_TRANSLATED_CHARS

  fun withRuns(translated: List<String>): List<FormattedText> {
    val result = segments.toMutableList()
    runs.forEachIndexed { i, run ->
      for (j in run.segments) result[j] = FormattedText("")
      result[run.segments.first] = FormattedText(run.leading + translated[i])
      result[run.segments.last] = FormattedText(result[run.segments.last].text + run.trailing)
    }
    return result
  }
}

private fun translated(format: Format?): Boolean = when (format) {
  null -> true
  is Format.Bold -> true
  is Format.Italic -> true
  is Format.StrikeThrough -> true
  is Format.Small -> true
  is Format.Colored -> true
  is Format.Snippet -> false
  is Format.Secret -> false
  is Format.Uri -> false
  is Format.HyperLink -> false
  is Format.SimplexLink -> false
  is Format.SimplexName -> false
  is Format.ChainAddressLink -> false
  is Format.Command -> false
  is Format.Mention -> false
  is Format.Modal -> false
  is Format.Email -> false
  is Format.Phone -> false
  is Format.Escape -> false
  is Format.Markup -> false
  is Format.Unknown -> false
}

fun translatableText(text: String, formattedText: List<FormattedText>?, markdownBlocks: List<MarkdownBlock>?): TranslatableText {
  val segments = formattedText ?: FormattedText.plain(text)
  val code = BooleanArray(segments.size)
  markdownBlocks?.forEach { block ->
    if (block is MarkdownBlock.CodeBlock) {
      for (i in block.content.from.coerceIn(0, segments.size) until block.content.to.coerceIn(0, segments.size)) code[i] = true
    }
  }
  val runs = mutableListOf<TextRun>()
  var start = -1
  for (i in 0..segments.size) {
    val inRun = i < segments.size && !code[i] && translated(segments[i].format)
    if (inRun && start < 0) start = i
    if (!inRun && start >= 0) {
      val joined = (start until i).joinToString("") { segments[it].text }
      val body = joined.trim()
      if (body.any(Char::isLetter)) {
        val leading = joined.substring(0, joined.indexOf(body))
        runs += TextRun(start until i, leading, body, joined.substring(leading.length + body.length))
      }
      start = -1
    }
  }
  return TranslatableText(segments, if (isShortEmoji(text)) emptyList() else runs)
}

private val bidiControls = Regex("[\\u202A-\\u202E\\u2066-\\u2069\\u200E\\u200F]")

suspend fun translateMessage(
  engine: TranslationEngine,
  packs: TranslationPacks,
  text: String,
  formattedText: List<FormattedText>?,
  markdownBlocks: List<MarkdownBlock>?,
  target: TranslationLanguage,
  source: TranslationLanguage? = null
): TranslationResult {
  val message = translatableText(text, formattedText, markdownBlocks)
  if (!message.translatable) return TranslationResult.Failed(TranslationError.TooLong)
  val texts = message.runs.map { it.text }
  return try {
    val from = source ?: engine.detect(texts.joinToString("\n")).let { detected ->
      if (detected?.reliable == true) detected.language
      else return TranslationResult.SourceUndetected(listOfNotNull(detected?.language))
    }
    if (from == target) return TranslationResult.AlreadyInTarget(from)
    val route = translationRoute(from, target).map { (f, t) -> packs.pack(f, t) ?: return TranslationResult.SourceUnsupported(from) }
    val missing = route.filterNot(packs::installed)
    if (missing.isNotEmpty()) return TranslationResult.PacksMissing(from, missing)
    val translated = route.fold(texts) { ts, pack -> engine.translate(pack, ts) }
    TranslationResult.Translated(ItemTranslation.Shown(from, text, message.withRuns(translated.map { it.replace(bidiControls, "") })))
  } catch (e: TranslationException) {
    TranslationResult.Failed(e.error)
  }
}
