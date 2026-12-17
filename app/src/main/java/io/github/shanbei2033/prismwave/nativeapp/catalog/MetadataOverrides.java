package io.github.shanbei2033.prismwave.nativeapp.catalog;

import java.io.*;
import java.nio.file.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.util.*;

/** App-local presentation metadata only. Never opens a provider URI for writing. */
public final class MetadataOverrides {
    public static final class Value {
        private final String album, artworkUri, artist;
        Value(String album, String artworkUri, String artist) { this.album=album; this.artworkUri=artworkUri; this.artist=artist; }
        public String getAlbum() { return album; }
        public String getArtworkUri() { return artworkUri; }
        public String getArtist() { return artist; }
    }
    private final Path root;
    private final Path index;

    public MetadataOverrides(File filesDir) throws IOException {
        root = filesDir.toPath().resolve("metadata-overrides");
        Files.createDirectories(root);
        index = root.resolve("index.properties");
    }

    public synchronized Map<String, Value> snapshot() throws IOException {
        Properties p = read();
        var result = new LinkedHashMap<String, Value>();
        for (String key : p.stringPropertyNames()) {
            if (!key.endsWith(".id")) continue;
            String k = key.substring(0, key.length()-3);
            String cover = p.getProperty(k+".cover");
            String uri = null;
            if (cover != null && cover.matches("[a-f0-9]+\\.jpg")) {
                Path object = root.resolve(cover);
                if (Files.isRegularFile(object)) uri = object.toUri().toString();
            }
            result.put(p.getProperty(key), new Value(p.getProperty(k+".album"), uri, p.getProperty(k+".artist")));
        }
        return Collections.unmodifiableMap(result);
    }

    public synchronized void renameAlbum(Collection<String> trackIds, String input) throws IOException {
        String title = Objects.requireNonNull(input).trim();
        if (title.isEmpty() || title.length()>255 || title.codePoints().anyMatch(Character::isISOControl))
            throw new IllegalArgumentException("专辑名称须为 1 到 255 个字符，不能包含控制字符。");
        if (trackIds.isEmpty()) throw new IllegalArgumentException("没有选中曲目。");
        Properties p = read();
        for (String id : trackIds) {
            String key = key(id);
            p.setProperty(key+".id", id); p.setProperty(key+".album", title);
        }
        save(p);
    }

    public synchronized void renameArtist(Collection<String> trackIds, String input) throws IOException {
        String name = Objects.requireNonNull(input).trim();
        if (name.isEmpty() || name.length()>255 || name.codePoints().anyMatch(Character::isISOControl))
            throw new IllegalArgumentException("艺人名称须为 1 到 255 个字符，不能包含控制字符。");
        if (trackIds.isEmpty()) throw new IllegalArgumentException("没有选中曲目。");
        Properties p = read();
        for (String id : trackIds) {
            String key = key(id);
            p.setProperty(key+".id", id); p.setProperty(key+".artist", name);
        }
        save(p);
    }

    /** Input must be a bounded JPEG freshly decoded/re-encoded by the platform image picker. */
    public synchronized void replaceCover(Collection<String> trackIds, byte[] jpeg) throws IOException {
        if (trackIds.isEmpty()) throw new IllegalArgumentException("没有选中曲目。");
        if (jpeg.length < 10 || jpeg.length > 4*1024*1024
            || jpeg[0] != (byte)0xff || jpeg[1] != (byte)0xd8
            || jpeg[jpeg.length-2] != (byte)0xff || jpeg[jpeg.length-1] != (byte)0xd9)
            throw new IllegalArgumentException("封面必须为经过验证的 JPEG 图片。");
        String name = hash(jpeg) + ".jpg";
        Path object = root.resolve(name);
        if (!Files.exists(object)) commit(object,jpeg);
        Properties p = read();
        for (String id : trackIds) {
            String key = key(id);
            p.setProperty(key+".id",id); p.setProperty(key+".cover",name);
        }
        save(p);
    }

    public synchronized void clear(Collection<String> trackIds) throws IOException {
        Properties p = read();
        for (String id:trackIds) {
            String k=key(id);
            p.remove(k+".id"); p.remove(k+".album"); p.remove(k+".cover"); p.remove(k+".artist");
        }
        save(p);
    }

    private Properties read() throws IOException {
        Properties p = new Properties();
        if(Files.exists(index)) try(InputStream in=Files.newInputStream(index)){p.load(in);}
        return p;
    }
    private void save(Properties p) throws IOException {
        var bytes = new ByteArrayOutputStream();
        p.store(bytes,null);
        commit(index, bytes.toByteArray());
    }
    private static void commit(Path target, byte[] data) throws IOException {
        Path temp = Files.createTempFile(target.getParent(), "override-", ".tmp");
        try {
            try (FileOutputStream out = new FileOutputStream(temp.toFile())) {
                out.write(data); out.getFD().sync();
            }
            Files.move(temp,target,StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);
        } finally { Files.deleteIfExists(temp); }
    }
    private static String key(String id) {
        if (id == null || id.trim().isEmpty()) throw new IllegalArgumentException("无效曲目标识。");
        return hash(id.getBytes(StandardCharsets.UTF_8));
    }
    private static String hash(byte[] bytes) {
        try {
            byte[] digest = MessageDigest.getInstance("SHA-256").digest(bytes);
            var out = new StringBuilder(64);
            for (byte b : digest) { out.append(Character.forDigit((b>>>4)&15,16)); out.append(Character.forDigit(b&15,16)); }
            return out.toString();
        } catch (NoSuchAlgorithmException fatal) { throw new AssertionError(fatal); }
    }
}
