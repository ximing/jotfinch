package plus.aimo.jotfinch;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.database.Cursor;
import android.graphics.Bitmap;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.IOException;

/** This provider only exists in the test APK and can never resolve arbitrary paths. */
public class SampleProvider extends ContentProvider {
    public boolean onCreate() { return true; }
    public String getType(Uri uri) { return "image/png"; }
    public Cursor query(Uri uri, String[] projection, String selection, String[] args, String sort) { return null; }
    public Uri insert(Uri uri, ContentValues values) { throw new UnsupportedOperationException(); }
    public int delete(Uri uri, String selection, String[] args) { throw new UnsupportedOperationException(); }
    public int update(Uri uri, ContentValues values, String selection, String[] args) { throw new UnsupportedOperationException(); }
    @Override public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        int index = "/1.png".equals(uri.getPath()) ? 1 : "/2.png".equals(uri.getPath()) ? 2 : 0;
        if (index == 0 || !"r".equals(mode)) throw new FileNotFoundException();
        File sample = new File(getContext().getCacheDir(), "synthetic-" + index + ".png");
        Bitmap pixels = Bitmap.createBitmap(40 + index, 28 + index, Bitmap.Config.ARGB_8888);
        pixels.eraseColor(index == 1 ? android.graphics.Color.RED : android.graphics.Color.BLUE);
        try (FileOutputStream stream = new FileOutputStream(sample)) {
            pixels.compress(Bitmap.CompressFormat.PNG, 100, stream);
        } catch (IOException error) { throw new FileNotFoundException(); }
        finally { pixels.recycle(); }
        return ParcelFileDescriptor.open(sample, ParcelFileDescriptor.MODE_READ_ONLY);
    }
}
