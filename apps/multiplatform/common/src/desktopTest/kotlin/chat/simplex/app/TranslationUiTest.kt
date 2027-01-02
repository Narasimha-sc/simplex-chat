package chat.simplex.app

import androidx.compose.foundation.layout.Box
import androidx.compose.material.Text
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.*
import androidx.compose.ui.unit.dp
import chat.simplex.common.model.*
import chat.simplex.common.platform.HelperTranslationEngine
import chat.simplex.common.platform.translationEngine
import chat.simplex.common.ui.theme.SimpleXTheme
import chat.simplex.common.views.helpers.*
import org.junit.Assume.assumeTrue
import java.io.File
import java.util.Locale
import kotlin.test.*

@OptIn(ExperimentalTestApi::class)
class TranslationUiTest {
  private val es = TranslationLanguage("es")
  private val spanish = "Hola, nos vemos mañana en la estación."

  private class FakeEngine(val detected: String = "es"): TranslationEngine {
    override suspend fun detect(text: String) = DetectedLanguage(TranslationLanguage(detected), true)
    override suspend fun translate(pack: LanguagePack, texts: List<String>) = texts.map { "[${pack.name}] $it" }
    override suspend fun decompress(compressed: File, to: File) {}
  }

  private object AllInstalled: TranslationPacks {
    override fun pack(from: TranslationLanguage, to: TranslationLanguage) = TranslationPackStore.pack(from, to)
    override fun installed(pack: LanguagePack) = true
  }

  private fun withTranslation(engine: TranslationEngine?, packs: TranslationPacks, test: ComposeUiTest.() -> Unit) {
    val locale = Locale.getDefault()
    val previousEngine = translationEngine
    val previousPacks = translationPacks
    Locale.setDefault(Locale.US)
    translationEngine = engine
    translationPacks = packs
    try {
      runComposeUiTest {
        chat.simplex.common.simplexWindowState.windowState = androidx.compose.ui.window.WindowState(size = androidx.compose.ui.unit.DpSize(1024.dp, 768.dp))
        val items = listOf(
          ChatItem.getSampleData(1_000_001L, CIDirection.DirectRcv(), text = spanish, status = CIStatus.RcvRead()),
          ChatItem.getSampleData(1_000_002L, CIDirection.DirectRcv(), text = "😀", status = CIStatus.RcvRead())
        )
        val chat = mutableStateOf<Chat?>(Chat.sampleData)
        setContent {
          SimpleXTheme {
            AppBarHandler.appBarMaxHeightPx = with(LocalDensity.current) { AppBarHeight.roundToPx() }
            CompositionLocalProvider(LocalAppBarHandler provides rememberAppBarHandler()) {
              Box {
                ChatWithItems(items, chat)
                AlertManager.shared.showInView()
              }
            }
          }
        }
        test()
      }
    } finally {
      translationEngine = previousEngine
      translationPacks = previousPacks
      Locale.setDefault(locale)
      AlertManager.shared.hideAllAlerts()
    }
  }

  private fun ComposeUiTest.shown(text: String): Boolean =
    onAllNodes(hasText(text, substring = true), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

  private fun ComposeUiTest.openMenu(text: String) {
    onAllNodes(hasText(text, substring = true), useUnmergedTree = true)[0].performMouseInput { rightClick(center) }
    waitForIdle()
  }

  private fun ComposeUiTest.closeMenu() {
    onAllNodesWithText("Copy")[0].performClick()
    waitForIdle()
  }

  @Test
  fun translateAndShowOriginal() = withTranslation(FakeEngine(), AllInstalled) {
    openMenu("Hola")
    assertTrue(shown("Translate"))
    onNodeWithText("Translate").performClick()
    waitUntil(timeoutMillis = 5_000) { shown("[es-en] Hola") }
    assertTrue(shown("Translated from Spanish"))
    openMenu("[es-en] Hola")
    assertTrue(shown("Show original"))
    assertFalse(onAllNodesWithText("Translate").fetchSemanticsNodes().isNotEmpty())
    onNodeWithText("Show original").performClick()
    waitUntil(timeoutMillis = 5_000) { !shown("[es-en]") }
    assertTrue(shown(spanish))
    assertFalse(shown("Translated from"))
  }

  @Test
  fun emojiMessageHasNoTranslateItem() = withTranslation(FakeEngine(), AllInstalled) {
    openMenu("😀")
    assertTrue(shown("Copy"))
    assertFalse(shown("Translate"))
    closeMenu()
  }

  @Test
  fun noTranslateItemWithoutEngine() = withTranslation(null, AllInstalled) {
    openMenu("Hola")
    assertTrue(shown("Copy"))
    assertFalse(shown("Translate"))
    closeMenu()
  }

  @Test
  fun missingPackAsksBeforeDownload() = withTranslation(FakeEngine(), object: TranslationPacks {
    override fun pack(from: TranslationLanguage, to: TranslationLanguage) = TranslationPackStore.pack(from, to)
    override fun installed(pack: LanguagePack) = false
  }) {
    openMenu("Hola")
    onNodeWithText("Translate").performClick()
    waitUntil(timeoutMillis = 5_000) { shown("Language pack needed") }
    assertTrue(shown("Spanish → English"))
    assertTrue(shown("Download"))
    assertTrue(shown(spanish))
    assertFalse(shown("Translated from"))
  }

  @Test
  fun alreadyInTargetOffersSourceLanguagesAndTranslatesFromThePickedOne() = withTranslation(FakeEngine("en"), AllInstalled) {
    openMenu("Hola")
    onNodeWithText("Translate").performClick()
    waitUntil(timeoutMillis = 5_000) { shown("Message is already in English") }
    onNodeWithText("Translate from…").performClick()
    waitUntil(timeoutMillis = 5_000) { shown("Spanish") }
    assertFalse(shown("Message is already in English"))
    onNodeWithText("Spanish").performScrollTo().performClick()
    waitUntil(timeoutMillis = 5_000) { shown("[es-en] Hola") }
    assertTrue(shown("Translated from Spanish"))
  }

  @Test
  fun realEngineTranslatesSpanish() {
    val helper = System.getenv("SIMPLEX_TRANSLATOR")
    val packDir = System.getenv("SIMPLEX_TRANSLATION_TEST_PACK")
    assumeTrue(helper != null && packDir != null)
    val pack = TranslationPackStore.pack(es, TranslationLanguage.english)!!
    val engine = HelperTranslationEngine(File(helper))
    pack.files.forEach { f ->
      val target = TranslationPackStore.file(pack, f)
      target.parentFile.mkdirs()
      File(packDir, f.name).copyTo(target, overwrite = true)
    }
    try {
      assertTrue(TranslationPackStore.installed(pack))
      withTranslation(engine, TranslationPackStore) {
        openMenu("Hola")
        onNodeWithText("Translate").performClick()
        waitUntil(timeoutMillis = 30_000) { shown("Translated from Spanish") }
        assertTrue(shown("station"), "translated text is shown")
        assertFalse(shown("estación"))
      }
    } finally {
      engine.stop()
      TranslationPackStore.delete(pack)
    }
  }
}
