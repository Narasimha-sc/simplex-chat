package chat.simplex.app

import chat.simplex.common.model.*
import kotlinx.coroutines.runBlocking
import java.util.Locale
import kotlin.test.*

class TranslationTest {
  private val en = TranslationLanguage.english
  private val es = TranslationLanguage("es")
  private val de = TranslationLanguage("de")
  private val uiLanguages = listOf("en", "de", "in", "iw", "pt-BR", "zh-CN", "lt")

  private fun pack(from: TranslationLanguage, to: TranslationLanguage) = LanguagePack(from, to, emptyList())

  private class Packs(val catalogue: List<LanguagePack>, val installedNames: Set<String>): TranslationPacks {
    override fun pack(from: TranslationLanguage, to: TranslationLanguage) = catalogue.firstOrNull { it.from == from && it.to == to }
    override fun installed(pack: LanguagePack) = pack.name in installedNames
  }

  private class Engine(val detected: DetectedLanguage?, val error: TranslationError? = null): TranslationEngine {
    val seen = mutableListOf<String>()
    override suspend fun detect(text: String): DetectedLanguage? {
      seen += text
      return detected
    }
    override suspend fun translate(pack: LanguagePack, texts: List<String>): List<String> {
      if (error != null) throw TranslationException(error)
      seen += texts
      return texts.map { "[${pack.name}]$it" }
    }
    override suspend fun decompress(compressed: java.io.File, to: java.io.File) {}
  }

  private val allPacks = listOf(pack(es, en), pack(en, es), pack(de, en), pack(en, de), pack(en, TranslationLanguage("id")), pack(en, TranslationLanguage("he")), pack(en, TranslationLanguage("pt")), pack(en, TranslationLanguage("zh")))

  private fun target(tag: String) = translationTarget(uiLanguages, Locale.forLanguageTag(tag), Packs(allPacks, emptySet())).code

  @Test
  fun targetIsTheUiLanguage() {
    assertEquals("en", target("en-US"))
    assertEquals("de", target("de-AT"))
    assertEquals("id", target("in"))
    assertEquals("id", target("id-ID"))
    assertEquals("he", target("iw"))
    assertEquals("he", target("he-IL"))
    assertEquals("pt", target("pt-BR"))
    assertEquals("zh", target("zh-CN"))
  }

  @Test
  fun targetIsEnglishOutsideTheUiLanguagesOrWithoutPack() {
    assertEquals("en", target("sv-SE"))
    assertEquals("en", target("es-ES"))
    assertEquals("en", target("lt-LT"))
  }

  @Test
  fun routePivotsThroughEnglish() {
    assertEquals(listOf(es to en), translationRoute(es, en))
    assertEquals(listOf(en to de), translationRoute(en, de))
    assertEquals(listOf(es to en, en to de), translationRoute(es, de))
  }

  @Test
  fun plainTextIsOneRunWithEdgeWhitespaceKept() {
    val t = translatableText("  hola mundo\n", null, null)
    assertEquals(1, t.runs.size)
    assertEquals("hola mundo", t.runs[0].text)
    assertEquals(listOf("  HELLO\n"), t.withRuns(listOf("HELLO")).map { it.text })
  }

  @Test
  fun preservedSegmentsAreTheSameObjectsAndSecretsStayOut() {
    val link = FormattedText("https://example.com", Format.Uri())
    val secret = FormattedText("clave", Format.Secret())
    val mention = FormattedText("@ana", Format.Mention("ana"))
    val code = FormattedText("val x = 1", Format.Snippet())
    val fts = listOf(FormattedText("mira "), link, FormattedText(" y "), FormattedText("esto", Format.Bold()), FormattedText(" "), secret, mention, code, FormattedText(" adios"))
    val t = translatableText(fts.joinToString("") { it.text }, fts, null)
    assertEquals(listOf("mira", "y esto", "adios"), t.runs.map { it.text })
    val result = t.withRuns(listOf("look", "and this", "bye"))
    assertEquals(fts.size, result.size)
    assertSame(link, result[1])
    assertSame(secret, result[5])
    assertSame(mention, result[6])
    assertSame(code, result[7])
    assertEquals(listOf("look ", " and this", "", " ", " bye"), listOf(result[0], result[2], result[3], result[4], result[8]).map { it.text })
    assertTrue(result.filter { it !== link && it !== secret && it !== mention && it !== code }.all { it.format == null })
  }

  @Test
  fun codeBlockSegmentsAreKept() {
    val fence = FormattedText("```", Format.Markup(BlockToken.FenceMark()))
    val body = FormattedText("hola mundo")
    val fts = listOf(FormattedText("texto"), FormattedText("\n", Format.Markup(BlockToken.LineBreak())), fence, body, fence)
    val blocks = listOf(MarkdownBlock.Paragraph(SegmentRange(0, 1)), MarkdownBlock.CodeBlock(content = SegmentRange(3, 4)))
    val t = translatableText(fts.joinToString("") { it.text }, fts, blocks)
    assertEquals(listOf("texto"), t.runs.map { it.text })
    assertSame(body, t.withRuns(listOf("text"))[3])
  }

  @Test
  fun trailingNewlineBeforeAStrippedLinkStaysInTheLastSegmentOfTheRun() {
    val link = FormattedText("https://simplex.chat/contact", Format.Uri())
    val fts = listOf(FormattedText("hola "), FormattedText("mundo", Format.Italic()), FormattedText("\n"), link)
    val result = translatableText(fts.joinToString("") { it.text }, fts, null).withRuns(listOf("hello world"))
    assertEquals(listOf("hello world", "", "\n", link.text), result.map { it.text })
  }

  @Test
  fun textWithoutLettersIsNotTranslatable() {
    assertFalse(translatableText("😀", null, null).translatable)
    assertFalse(translatableText("123 + 456", null, null).translatable)
    assertFalse(translatableText("https://example.com", listOf(FormattedText("https://example.com", Format.Uri())), null).translatable)
    assertFalse(translatableText("a".repeat(MAX_TRANSLATED_CHARS + 1), null, null).translatable)
    assertTrue(translatableText("hola", null, null).translatable)
  }

  private fun translate(engine: Engine, installed: Set<String>, target: TranslationLanguage, source: TranslationLanguage? = null, text: String = "hola") =
    runBlocking { translateMessage(engine, Packs(allPacks, installed), text, null, null, target, source) }

  @Test
  fun translatesThroughEnglish() {
    val r = translate(Engine(DetectedLanguage(es, true)), setOf("es-en", "en-de"), de)
    assertIs<TranslationResult.Translated>(r)
    assertEquals("[en-de][es-en]hola", r.translation.text)
    assertEquals("hola", r.translation.sourceText)
    assertEquals(es, r.translation.source)
  }

  @Test
  fun everyOtherResult() {
    assertIs<TranslationResult.AlreadyInTarget>(translate(Engine(DetectedLanguage(en, true)), emptySet(), en))
    val undetected = translate(Engine(DetectedLanguage(es, false)), emptySet(), en)
    assertIs<TranslationResult.SourceUndetected>(undetected)
    assertEquals(listOf(es), undetected.candidates)
    assertIs<TranslationResult.SourceUndetected>(translate(Engine(null), emptySet(), en))
    assertIs<TranslationResult.SourceUnsupported>(translate(Engine(DetectedLanguage(TranslationLanguage("xx"), true)), emptySet(), en))
    val missing = translate(Engine(DetectedLanguage(es, true)), setOf("es-en"), de)
    assertIs<TranslationResult.PacksMissing>(missing)
    assertEquals(listOf("en-de"), missing.packs.map { it.name })
    val failed = translate(Engine(DetectedLanguage(es, true), TranslationError.EngineCrashed), setOf("es-en"), en)
    assertIs<TranslationResult.Failed>(failed)
    assertSame(TranslationError.EngineCrashed, failed.error)
  }

  @Test
  fun givenSourceSkipsDetectionAndBidiControlsAreRemoved() {
    val engine = Engine(null)
    val r = translate(engine, setOf("es-en"), en, source = es, text = "ho\u202Ela")
    assertIs<TranslationResult.Translated>(r)
    assertEquals("[es-en]hola", r.translation.text)
    assertEquals(listOf("ho\u202Ela"), engine.seen)
  }

  @Test
  fun secretsNeverReachTheEngine() {
    val fts = listOf(FormattedText("hola "), FormattedText("clave", Format.Secret()))
    val engine = Engine(DetectedLanguage(es, true))
    runBlocking { translateMessage(engine, Packs(allPacks, setOf("es-en")), "hola #clave#", fts, null, en) }
    assertTrue(engine.seen.none { it.contains("clave") })
  }
}
