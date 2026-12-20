package plus.aimo.jotfinch;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;

/** A second UID deliberately grants read access to two synthetic images, never personal media. */
public class SampleGrant extends BroadcastReceiver {
    @Override public void onReceive(Context context, Intent intent) {
        String owner = context.getPackageName();
        if (!owner.endsWith(".debug.test")) return;
        String target = owner.substring(0, owner.length() - 5);
        for (int i = 1; i <= 2; i++) {
            Uri uri = Uri.parse("content://" + owner + ".test-images/" + i + ".png");
            context.grantUriPermission(target, uri, Intent.FLAG_GRANT_READ_URI_PERMISSION);
        }
    }
}
