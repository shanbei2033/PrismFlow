package io.github.shanbei2033.prismwave.nativeapp.catalog;
import android.content.ContentResolver;
import android.graphics.Bitmap;
import android.graphics.ImageDecoder;
import java.nio.ByteBuffer;
import android.net.Uri;
import java.io.*;
/** Use ACTION_OPEN_DOCUMENT image/*. Decode the opted-in document once, off main thread. */
public final class AndroidMetadataCover {
    private static final int MAX_INPUT = 16*1024*1024;
    public static byte[] decode(ContentResolver resolver, Uri uri) throws IOException {
        if (!"content".equals(uri.getScheme())) throw new IOException("请选择系统文件中的图片。");
        byte[] bytes;
        try (InputStream in=resolver.openInputStream(uri); var out=new ByteArrayOutputStream()) {
            if(in==null) throw new IOException("无法读取图片。");
            byte[] b=new byte[16384]; int n;
            while((n=in.read(b))!=-1) {
                if(out.size()+n>MAX_INPUT) throw new IOException("图片文件太大。");
                out.write(b,0,n);
            }
            bytes=out.toByteArray();
        }
        Bitmap bmp=decodeCover(bytes, 1536);
        try (var out=new ByteArrayOutputStream()) {
            // Both manual cover stores enforce a 4 MiB final JPEG cap.
            for (int quality : new int[] { 93, 85, 75 }) {
                out.reset();
                if (!bmp.compress(Bitmap.CompressFormat.JPEG, quality, out))
                    throw new IOException("无法处理图片。");
                if (out.size() <= 4*1024*1024) return out.toByteArray();
            }
            throw new IOException("封面压缩后仍超过 4 MB。");
        } finally { bmp.recycle(); }
    }

    /** Exact edge cap, never enlarge a small source. Avoid halving 1025 px to 513 px. */
    public static Bitmap decodeCover(byte[] bytes, int maxEdge) throws IOException {
        if (bytes.length == 0 || bytes.length > MAX_INPUT || maxEdge < 1 || maxEdge > 1536)
            throw new IOException("图片大小不合适。");
        return ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(bytes)),
            (decoder, info, source) -> {
                int w = info.getSize().getWidth(), h = info.getSize().getHeight();
                int edge = Math.max(w,h);
                if (w <= 0 || h <= 0 || edge > 16384 || (long) w*h > 64L*1024*1024)
                    throw new IllegalArgumentException("图片无法解码或分辨率过大。");
                decoder.setAllocator(ImageDecoder.ALLOCATOR_SOFTWARE);
                decoder.setTargetColorSpace(android.graphics.ColorSpace.get(android.graphics.ColorSpace.Named.SRGB));
                if (edge > maxEdge) decoder.setTargetSize(
                    Math.max(1,Math.round((float)w * maxEdge / edge)),
                    Math.max(1,Math.round((float)h * maxEdge / edge)));
            });
    }
}
