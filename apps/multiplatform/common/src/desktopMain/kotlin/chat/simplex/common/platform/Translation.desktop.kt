package chat.simplex.common.platform

import chat.simplex.common.model.*
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.*

private const val TRANSLATOR_TIMEOUT_MS = 60_000L
private const val MAX_TRANSLATOR_FRAME = 1 shl 22

actual fun platformTranslationEngine(): TranslationEngine? = translatorExecutable()?.let(::HelperTranslationEngine)

private fun translatorExecutable(): File? {
  val name = if (desktopPlatform.isWindows()) "simplex-translator.exe" else "simplex-translator"
  val candidates = listOfNotNull(
    System.getenv("SIMPLEX_TRANSLATOR")?.let(::File),
    System.getProperty("compose.application.resources.dir")?.let { File(it, name) }
  )
  return candidates.firstOrNull { it.isFile && it.canExecute() }
}

class HelperTranslationEngine(private val executable: File): TranslationEngine {
  private val mutex = Mutex()
  private var process: Process? = null

  override suspend fun detect(text: String): DetectedLanguage? {
    val r = request('D', listOf(text))
    val code = r.getOrNull(0).orEmpty()
    return if (code.isEmpty() || code == "un") null else DetectedLanguage(TranslationLanguage.fromTag(code), r.getOrNull(1) == "1")
  }

  override suspend fun translate(pack: LanguagePack, texts: List<String>): List<String> {
    fun path(role: PackFileRole) = pack.files.firstOrNull { it.role == role }?.let { TranslationPackStore.file(pack, it).absolutePath }
    val vocabs = listOfNotNull(path(PackFileRole.Vocab), path(PackFileRole.SrcVocab), path(PackFileRole.TrgVocab))
    val model = path(PackFileRole.Model)
    val shortlist = path(PackFileRole.Shortlist)
    if (model == null || shortlist == null || vocabs.isEmpty()) throw TranslationException(TranslationError.EngineFailed)
    val r = request('T', listOf(pack.from.code, pack.to.code, model, shortlist, vocabs.size.toString()) + vocabs + texts)
    if (r.size != texts.size) throw TranslationException(TranslationError.EngineFailed)
    return r
  }

  override suspend fun decompress(compressed: File, to: File) {
    request('Z', listOf(compressed.absolutePath, to.absolutePath))
  }

  fun stop() {
    process?.destroyForcibly()
    process = null
  }

  private suspend fun request(op: Char, args: List<String>): List<String> = mutex.withLock {
    withContext(Dispatchers.IO) {
      val p = process?.takeIf { it.isAlive } ?: ProcessBuilder(executable.absolutePath).redirectError(ProcessBuilder.Redirect.DISCARD).start().also { process = it }
      val watchdog = launch {
        delay(TRANSLATOR_TIMEOUT_MS)
        p.destroyForcibly()
      }
      try {
        val payload = ByteArrayOutputStream()
        DataOutputStream(payload).run {
          writeByte(op.code)
          args.forEach {
            val bytes = it.toByteArray()
            writeInt(bytes.size)
            write(bytes)
          }
        }
        DataOutputStream(p.outputStream).run {
          writeInt(payload.size())
          write(payload.toByteArray())
          flush()
        }
        val input = DataInputStream(p.inputStream)
        val size = input.readInt()
        if (size !in 1..MAX_TRANSLATOR_FRAME) throw IOException("invalid frame size")
        val frame = DataInputStream(ByteArrayInputStream(ByteArray(size).also(input::readFully)))
        val ok = frame.readByte().toInt() == 0
        val strings = mutableListOf<String>()
        while (frame.available() > 0) strings += String(ByteArray(frame.readInt()).also(frame::readFully))
        if (!ok) {
          Log.e(TAG, "translator error: ${strings.firstOrNull()}")
          throw TranslationException(TranslationError.EngineFailed)
        }
        strings
      } catch (e: IOException) {
        p.destroyForcibly()
        process = null
        throw TranslationException(if (watchdog.isCompleted) TranslationError.TimedOut else TranslationError.EngineCrashed)
      } finally {
        watchdog.cancel()
      }
    }
  }
}
