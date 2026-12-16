package io.github.shanbei2033.prismwave.nativeapp.catalog;
import android.content.ContentResolver;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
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
        var options=new BitmapFactory.Options(); options.inJustDecodeBounds=true;
        BitmapFactory.decodeByteArray(bytes,0,bytes.length,options);
        if(options.outWidth<=0 || options.outHeight<=0 || options.outWidth>16384 || options.outHeight>16384)
            throw new IOException("图片无法解码或分辨率过大。");
        options.inJustDecodeBounds=false; options.inSampleSize=1;
        while(Math.max(options.outWidth,options.outHeight)/options.inSampleSize>1024) options.inSampleSize*=2;
        Bitmap bmp=BitmapFactory.decodeByteArray(bytes,0,bytes.length,options);
        if(bmp==null) throw new IOException("无法解码图片。");
        try(var out=new ByteArrayOutputStream()) {
            if(!bmp.compress(Bitmap.CompressFormat.JPEG,88,out)) throw new IOException("无法处理图片。");
            return out.toByteArray();
        } finally { bmp.recycle(); }
    }
}
