package io.github.simomagnus.universitynotes

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.net.Uri
import android.os.Build
import android.webkit.MimeTypeMap
import java.io.File

/**
 * «Apri con…» (canale [CHANNEL], vedi lib/core/services/external_launcher.dart):
 * la scelta dell'app di Android (Intent.createChooser) anche quando per quel
 * tipo di file c'è già un'app predefinita, e l'elenco delle app per la scheda
 * «Con cosa vuoi aprirlo?» di UniNotes.
 *
 * Il file passa all'altra app come `content://` del FileProvider di
 * open_filex (autorità `<pacchetto>.fileProvider.com.crazecoder.openfile`,
 * percorsi `root-path`), con il permesso di sola lettura.
 * `open` risponde "ok", "nessuna_app" o "errore".
 *
 * L'identificativo di un'app è `pacchetto/attività`: si salva nelle
 * impostazioni, e [openHandler] avvia solo un'attività che Android elenca ora
 * per questo file. L'elenco richiede il `<queries>` su ACTION_VIEW nel
 * manifest (Android 11+), non QUERY_ALL_PACKAGES.
 */
object OpenWith {
    const val CHANNEL = "io.github.simomagnus.universitynotes/apri_con"

    private fun viewIntent(activity: Activity, file: File): Intent {
        val uri = Uri.Builder()
            .scheme("content")
            .authority("${activity.packageName}.fileProvider.com.crazecoder.openfile")
            .encodedPath("/root" + Uri.encode(file.absolutePath, "/"))
            .build()
        val ext = file.extension.lowercase()
        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "*/*"
        return Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, mime)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }

    fun open(activity: Activity, path: String): String {
        val file = File(path)
        if (!file.isFile) return "errore"
        val view = viewIntent(activity, file)
        val chooser = Intent.createChooser(view, activity.getString(R.string.apri_con))
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        return try {
            activity.startActivity(chooser)
            "ok"
        } catch (e: ActivityNotFoundException) {
            "nessuna_app"
        } catch (e: Exception) {
            "errore"
        }
    }

    /** Attività che aprono [view], senza UniNotes. */
    private fun resolve(activity: Activity, view: Intent): List<ResolveInfo> {
        val pm = activity.packageManager
        val found = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.queryIntentActivities(
                view,
                PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong()),
            )
        } else {
            @Suppress("DEPRECATION")
            pm.queryIntentActivities(view, PackageManager.MATCH_DEFAULT_ONLY)
        }
        return found.filter {
            it.activityInfo != null && it.activityInfo.packageName != activity.packageName
        }
    }

    private fun idOf(info: ResolveInfo) =
        "${info.activityInfo.packageName}/${info.activityInfo.name}"

    /** Elenco per la scheda (`listHandlers`): non avvia niente. */
    fun handlers(activity: Activity, path: String): List<Map<String, Any>> {
        val file = File(path)
        if (!file.isFile) return emptyList()
        val pm = activity.packageManager
        return resolve(activity, viewIntent(activity, file))
            .distinctBy { idOf(it) }
            .map {
                mapOf(
                    "id" to idOf(it),
                    "name" to it.loadLabel(pm).toString(),
                    "recommended" to true,
                )
            }
    }

    /**
     * Apre il file con l'app [id] (`openWithHandler`), se è ancora nell'elenco.
     * Risponde "ok", "sconosciuto" o "errore".
     */
    fun openHandler(activity: Activity, path: String, id: String): String {
        val file = File(path)
        if (!file.isFile) return "errore"
        val view = viewIntent(activity, file)
        val info = resolve(activity, view).firstOrNull { idOf(it) == id }
            ?: return "sconosciuto"
        view.setClassName(info.activityInfo.packageName, info.activityInfo.name)
        return try {
            activity.startActivity(view)
            "ok"
        } catch (e: ActivityNotFoundException) {
            "sconosciuto"
        } catch (e: Exception) {
            "errore"
        }
    }
}
