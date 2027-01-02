package chat.simplex.app

import chat.simplex.common.model.*
import chat.simplex.common.platform.HelperTranslationEngine
import kotlinx.coroutines.runBlocking
import org.junit.Assume.assumeTrue
import java.io.File
import kotlin.test.*

class TranslationPacksTest {
  private val pack = TranslationPackStore.pack(TranslationLanguage("es"), TranslationLanguage.english)!!

  private fun withEngine(test: (HelperTranslationEngine) -> Unit) {
    val helper = System.getenv("SIMPLEX_TRANSLATOR")
    assumeTrue(helper != null)
    val engine = HelperTranslationEngine(File(helper))
    try {
      TranslationPackStore.wipe()
      test(engine)
    } finally {
      engine.stop()
      TranslationPackStore.wipe()
    }
  }

  @Test
  fun catalogueHasBothDirectionsForEveryUiLanguage() {
    val en = TranslationLanguage.english
    for (tag in chat.simplex.common.views.usersettings.uiLanguages.map { it.first }) {
      val language = TranslationLanguage.fromTag(tag)
      if (language != en) {
        assertNotNull(TranslationPackStore.pack(en, language), "en→${language.code}")
        assertNotNull(TranslationPackStore.pack(language, en), "${language.code}→en")
      }
    }
  }

  @Test
  fun importsCompressedFilesAndRejectsOtherFiles() = withEngine { engine ->
    val dir = System.getenv("SIMPLEX_TRANSLATION_TEST_ZST")
    assumeTrue(dir != null)
    runBlocking {
      assertFalse(TranslationPackStore.installed(pack))
      for (name in listOf("model.zst", "vocab.zst", "lex.zst")) assertNull(TranslationPackStore.importFile(engine, File(dir, name).inputStream()), name)
      assertTrue(TranslationPackStore.installed(pack))
      assertTrue(engine.translate(pack, listOf("Gracias.")).single().startsWith("Thank"))
      assertSame(PackError.Corrupted, TranslationPackStore.importFile(engine, "not a language pack".byteInputStream()))
      assertEquals(pack.files.size, TranslationPackStore.file(pack, pack.files[0]).parentFile.list()!!.size)
      assertTrue(TranslationPackStore.dir.list()!!.none { it.startsWith(".tmp-") })
      val reverse = TranslationPackStore.pack(TranslationLanguage.english, TranslationLanguage("es"))!!
      assertTrue(TranslationPackStore.file(reverse, reverse.files.first { it.role == PackFileRole.Vocab }).isFile)
      assertFalse(TranslationPackStore.installed(reverse))
      TranslationPackStore.delete(pack)
      assertFalse(TranslationPackStore.installed(pack))
    }
  }

  @Test
  fun downloadsAndInstallsPack() = withEngine { engine ->
    assumeTrue(System.getenv("SIMPLEX_TRANSLATION_NETWORK_TEST") == "1")
    runBlocking {
      var received = 0L
      assertNull(TranslationPackStore.install(engine, pack) { received = it })
      assertEquals(pack.size, received)
      assertTrue(TranslationPackStore.installed(pack))
      assertEquals(listOf(pack.name), TranslationPackStore.installedPacks().map { it.name })
      assertTrue(engine.translate(pack, listOf("Gracias.")).single().startsWith("Thank"))
    }
  }
}
