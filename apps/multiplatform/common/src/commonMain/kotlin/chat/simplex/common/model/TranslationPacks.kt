package chat.simplex.common.model

import chat.simplex.common.model.ChatController.appPrefs
import chat.simplex.common.platform.*
import chat.simplex.common.views.helpers.previewMutex
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.withLock
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.*
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.TimeUnit

const val TRANSLATION_PACKS_URL = "https://firefox-settings-attachments.cdn.mozilla.net/"

sealed class PackError {
  object InsufficientSpace: PackError()
  object ProxyUnavailable: PackError()
  object Network: PackError()
  object Corrupted: PackError()
  object Cancelled: PackError()
}

class PackException(val error: PackError): Exception()

var translationPacks: TranslationPacks = TranslationPackStore

object TranslationPackStore: TranslationPacks {
  val dir: File get() = File(wallpapersDir.parentFile, "translation")

  val sources: List<TranslationLanguage> get() =
    listOf(TranslationLanguage.english) + translationCatalogue.filter { it.to == TranslationLanguage.english }.map { it.from }

  override fun pack(from: TranslationLanguage, to: TranslationLanguage): LanguagePack? =
    translationCatalogue.firstOrNull { it.from == from && it.to == to }

  fun file(pack: LanguagePack, file: PackFile): File = File(File(dir, pack.name), file.name)

  override fun installed(pack: LanguagePack): Boolean =
    pack.files.all { file(pack, it).length() == it.decompressedSize }

  fun installedPacks(): List<LanguagePack> = translationCatalogue.filter(::installed)

  fun delete(pack: LanguagePack) {
    File(dir, pack.name).deleteRecursively()
  }

  fun wipe() {
    dir.deleteRecursively()
  }

  suspend fun importFile(engine: TranslationEngine, input: InputStream): PackError? = withContext(Dispatchers.IO) {
    dir.mkdirs()
    val imported = File(dir, ".tmp-${UUID.randomUUID()}.zst")
    val decompressed = File(dir, ".tmp-${UUID.randomUUID()}")
    try {
      input.use { i -> imported.outputStream().use { o -> i.copyTo(o) } }
      val hash = sha256(imported)
      fun packFiles(matches: (PackFile) -> Boolean) = translationCatalogue.flatMap { pack -> pack.files.filter(matches).map { pack to it } }
      val compressed = packFiles { it.sha256 == hash }
      val targets = compressed.ifEmpty { packFiles { it.decompressedSha256 == hash } }
      val f = targets.firstOrNull()?.second ?: throw PackException(PackError.Corrupted)
      val source = if (compressed.isEmpty()) imported else decompressed.also { engine.decompress(imported, it) }
      if (source.length() != f.decompressedSize || sha256(source) != f.decompressedSha256) throw PackException(PackError.Corrupted)
      for ((pack, packFile) in targets) {
        val target = file(pack, packFile)
        target.parentFile.mkdirs()
        source.copyTo(target, overwrite = true)
      }
      null
    } catch (e: PackException) {
      e.error
    } catch (e: TranslationException) {
      PackError.Corrupted
    } catch (e: IOException) {
      Log.e(TAG, "TranslationPackStore.importFile: ${e.stackTraceToString()}")
      PackError.Corrupted
    } finally {
      imported.delete()
      decompressed.delete()
    }
  }

  suspend fun install(engine: TranslationEngine, pack: LanguagePack, progress: (Long) -> Unit): PackError? = withContext(Dispatchers.IO) {
    val packDir = File(dir, pack.name)
    var done = 0L
    try {
      packDir.mkdirs()
      if (packDir.usableSpace < pack.size + pack.files.sumOf { it.decompressedSize }) throw PackException(PackError.InsufficientSpace)
      for (f in pack.files) {
        val target = file(pack, f)
        if (target.length() != f.decompressedSize) {
          val compressed = File(packDir, ".tmp-${UUID.randomUUID()}.zst")
          val decompressed = File(packDir, ".tmp-${UUID.randomUUID()}")
          try {
            downloadPackFile(f, compressed) { progress(done + it) }
            if (sha256(compressed) != f.sha256) throw PackException(PackError.Corrupted)
            engine.decompress(compressed, decompressed)
            if (decompressed.length() != f.decompressedSize || sha256(decompressed) != f.decompressedSha256) throw PackException(PackError.Corrupted)
            if (!decompressed.renameTo(target)) throw PackException(PackError.Corrupted)
          } finally {
            compressed.delete()
            decompressed.delete()
          }
        }
        done += f.size
        progress(done)
      }
      null
    } catch (e: PackException) {
      e.error
    } catch (e: TranslationException) {
      PackError.Corrupted
    } catch (e: CancellationException) {
      PackError.Cancelled
    } catch (e: IOException) {
      Log.e(TAG, "TranslationPackStore.install: ${e.stackTraceToString()}")
      PackError.Network
    }
  }
}

private fun sha256(file: File): String {
  val digest = MessageDigest.getInstance("SHA-256")
  file.inputStream().use { input ->
    val buffer = ByteArray(1 shl 16)
    while (true) {
      val n = input.read(buffer)
      if (n < 0) break
      digest.update(buffer, 0, n)
    }
  }
  return digest.digest().joinToString("") { "%02x".format(it) }
}

private class DownloadProxy(val proxy: Proxy, val authenticator: Authenticator)

private fun downloadProxy(): DownloadProxy? {
  if (!appPrefs.networkUseSocksProxy.get()) return null
  val p = appPrefs.networkProxy.get()
  if (p.port !in 1..65535) throw PackException(PackError.ProxyUnavailable)
  val host = p.host.ifBlank { "localhost" }
  val (user, password) = when (p.auth) {
    NetworkProxyAuth.USERNAME -> p.username to p.password
    NetworkProxyAuth.ISOLATE -> UUID.randomUUID().toString() to UUID.randomUUID().toString()
  }
  return DownloadProxy(
    Proxy(Proxy.Type.SOCKS, InetSocketAddress.createUnresolved(host, p.port)),
    object: Authenticator() {
      override fun getPasswordAuthentication(): PasswordAuthentication? =
        if (requestingHost == host && requestingPort == p.port) PasswordAuthentication(user, password.toCharArray()) else null
    }
  )
}

private suspend fun downloadPackFile(file: PackFile, to: File, progress: (Long) -> Unit) {
  val proxy = downloadProxy()
  val client = OkHttpClient.Builder()
    .proxy(proxy?.proxy ?: Proxy.NO_PROXY)
    .followRedirects(false)
    .followSslRedirects(false)
    .retryOnConnectionFailure(false)
    .connectTimeout(30, TimeUnit.SECONDS)
    .readTimeout(60, TimeUnit.SECONDS)
    .build()
  val request = Request.Builder().url(TRANSLATION_PACKS_URL + file.location).header("Accept-Encoding", "identity").build()
  val call = client.newCall(request)
  val response = previewMutex.withLock {
    val previous = Authenticator.getDefault()
    Authenticator.setDefault(proxy?.authenticator)
    try {
      runInterruptible { call.execute() }
    } finally {
      Authenticator.setDefault(previous)
    }
  }
  response.use { r ->
    val body = r.body
    if (r.code != 200 || body == null || r.header("Content-Encoding") != null) throw IOException("unexpected response ${r.code}")
    to.outputStream().use { output ->
      val input = body.byteStream()
      val buffer = ByteArray(1 shl 16)
      var received = 0L
      while (true) {
        currentCoroutineContext().ensureActive()
        val n = input.read(buffer)
        if (n < 0) break
        received += n
        if (received > file.size) throw PackException(PackError.Corrupted)
        output.write(buffer, 0, n)
        progress(received)
      }
      if (received != file.size) throw PackException(PackError.Corrupted)
    }
  }
  client.dispatcher.executorService.shutdown()
  client.connectionPool.evictAll()
}
