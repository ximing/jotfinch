package plus.aimo.jotfinch

import android.content.*
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.PersistableBundle
import androidx.core.content.FileProvider
import java.io.File

val imageKinds = setOf("image/png", "image/jpeg", "image/webp")
fun String.suffix() = when (this) {
    "image/png" -> "png"
    "image/jpeg" -> "jpg"
    "image/webp" -> "webp"
    else -> throw IllegalArgumentException()
}

fun File.mime(): String? {
    if (!isFile || length() !in 1L..IMAGE_LIMIT.toLong()) return null
    val info = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(path, info)
    if (info.outWidth <= 0 || info.outHeight <= 0 || info.outWidth.toLong() * info.outHeight > 64_000_000L) return null
    return info.outMimeType?.takeIf { it in imageKinds }
}

fun Workspace.stageImages(context: Context, uris: List<Uri>, shared: Boolean): List<Media> {
    val staged = mutableListOf<Media>()
    try {
        for (uri in uris) {
            require(uri.scheme == "content" && !uri.authority.isNullOrBlank())
            val resolver = context.contentResolver
            if (shared) {
                require(uri.authority?.substringAfterLast('@') != context.packageName + ".images")
                require(context.checkUriPermission(uri, android.os.Process.myPid(), android.os.Process.myUid(),
                    Intent.FLAG_GRANT_READ_URI_PERMISSION) == android.content.pm.PackageManager.PERMISSION_GRANTED)
            }
            val advertised = resolver.getType(uri)?.lowercase()
            require(advertised in imageKinds || advertised == null || advertised == "application/octet-stream")
            val id = uid()
            val dest = file(id)
            try {
                requireNotNull(resolver.openInputStream(uri)).use { input ->
                    dest.outputStream().use { input.limitedCopy(it) }
                }
                val mime = requireNotNull(dest.mime())
                require(advertised !in imageKinds || advertised == mime)
                requireNotNull(sampledImage(dest.path, 256)).recycle()
                staged += Media(id, mime, true)
            } catch (error: Exception) {
                dest.delete()
                throw error
            }
        }
        return staged
    } catch (error: Exception) {
        staged.forEach { file(it.id).delete() }
        throw error
    }
}

// Only explicit, random-named clipboard copies are addressable through the content provider.
fun Context.clipboardImage(source: File, mime: String): Uri {
    val parent = File(cacheDir, "clipboard").apply { mkdirs() }
    parent.listFiles()?.filter { it.lastModified() < System.currentTimeMillis() - 3600_000L }?.forEach { it.delete() }
    val copy = File(parent, uid() + "." + mime.suffix())
    source.copyTo(copy)
    return FileProvider.getUriForFile(this, "$packageName.images", copy)
}

fun Context.copyPicture(uri: Uri) {
    val clip = ClipData.newUri(contentResolver, "图片", uri)
    if (Build.VERSION.SDK_INT >= 33) {
        clip.description.extras = PersistableBundle().apply { putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true) }
    }
    getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
}

fun Context.writeDocument(source: File, uri: Uri) {
    require(uri.scheme == "content" && source.isFile && source.length() > 0)
    requireNotNull(contentResolver.openOutputStream(uri, "wt")).use { output ->
        check(source.inputStream().use { it.copyTo(output) } == source.length())
    }
}
