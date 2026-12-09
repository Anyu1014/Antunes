package com.antunes.app;

import android.util.Base64;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import javax.crypto.Cipher;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * 汽水音乐加密 MP4/M4A 音轨解密器（1:1 移植自 iOS QishuiAudio.swift）。
 * 支持从 play_auth / spade_a 提取 16 字节 AES-128-CTR 密钥，
 * 解析 moov / stsz / stsd / senc / mdat，逐 sample 解密并替换 enca -> 原始编码格式后落盘。
 */
final class QishuiAudio {
    private static final class Box {
        final String type;
        final int start;
        final int payloadStart;
        final int end;

        Box(String type, int start, int payloadStart, int end) {
            this.type = type;
            this.start = start;
            this.payloadStart = payloadStart;
            this.end = end;
        }

        int payloadLength() {
            return end - payloadStart;
        }
    }

    static byte[] keyFromPlayAuth(String playAuth) throws IOException {
        if (playAuth == null || playAuth.trim().isEmpty()) {
            throw new IOException("缺少汽水音轨解密凭据");
        }
        byte[] data;
        try {
            data = Base64.decode(playAuth.trim(), Base64.DEFAULT);
        } catch (Exception e) {
            throw new IOException("汽水音轨凭据 Base64 无效");
        }
        if (data == null || data.length < 3) {
            throw new IOException("汽水音轨凭据长度无效");
        }
        int padding = ((data[0] & 0xFF) ^ (data[1] & 0xFF) ^ (data[2] & 0xFF)) - 48;
        if (padding < 0 || padding > data.length - 2) {
            throw new IOException("汽水音轨凭据填充长度无效");
        }
        int encLen = data.length - padding - 1;
        if (encLen <= 0) throw new IOException("汽水音轨凭据为空");
        int[] encoded = new int[encLen];
        for (int i = 0; i < encLen; i++) encoded[i] = data[1 + i] & 0xFF;

        int[] prefix = {0xfa, 0x55};
        byte[] decoded = new byte[encLen];
        for (int i = 0; i < encLen; i++) {
            int previous = i < 2 ? prefix[i] : encoded[i - 2];
            int value = (encoded[i] ^ previous) - Integer.bitCount(i) - 21;
            if (value < 0) value += 255;
            decoded[i] = (byte) (value & 0xFF);
        }
        if (decoded.length < 33) throw new IOException("汽水音轨密钥长度不足");
        int skip;
        try {
            skip = Integer.parseInt(String.valueOf((char) (decoded[0] & 0xFF)), 36);
        } catch (Exception e) {
            throw new IOException("汽水音轨密钥前缀无效");
        }
        if (decoded.length - skip != 33) {
            throw new IOException("汽水音轨密钥校验失败");
        }
        String hex = new String(decoded, 1, 32, StandardCharsets.US_ASCII);
        byte[] key = new byte[16];
        for (int i = 0; i < 16; i++) {
            int hi = Character.digit(hex.charAt(i * 2), 16);
            int lo = Character.digit(hex.charAt(i * 2 + 1), 16);
            if (hi < 0 || lo < 0) throw new IOException("汽水音轨密钥十六进制无效");
            key[i] = (byte) ((hi << 4) | lo);
        }
        return key;
    }

    private static long readUInt(ByteBuffer bytes, int offset, int count) {
        long v = 0;
        for (int i = 0; i < count; i++) {
            v = (v << 8) | (bytes.get(offset + i) & 0xFFL);
        }
        return v;
    }

    private static byte[] slice(ByteBuffer bytes, int from, int to) {
        int length = to - from;
        if (length <= 0) return new byte[0];
        byte[] out = new byte[length];
        ByteBuffer view = bytes.duplicate();
        view.position(from);
        view.get(out, 0, length);
        return out;
    }

    private static List<Box> parseBoxes(ByteBuffer bytes, int start, int end) throws IOException {
        List<Box> out = new ArrayList<>();
        int cursor = start;
        while (cursor < end) {
            int remaining = end - cursor;
            if (remaining < 8 || out.size() >= 8192) throw new IOException("MP4 结构异常");
            long size = readUInt(bytes, cursor, 4);
            int header = (size == 1) ? 16 : 8;
            if (size == 1) {
                if (remaining < header) throw new IOException("MP4 扩展盒异常");
                size = readUInt(bytes, cursor + 8, 8);
            } else if (size == 0) {
                size = remaining;
            }
            if (size < header || size > remaining) throw new IOException("MP4 盒尺寸越界");
            int boxEnd = cursor + (int) size;
            String type = new String(slice(bytes, cursor + 4, cursor + 8), StandardCharsets.ISO_8859_1);
            out.add(new Box(type, cursor, cursor + header, boxEnd));
            cursor = boxEnd;
        }
        return out;
    }

    private static Box findBox(List<Box> boxes, String type) {
        for (Box b : boxes) {
            if (type.equals(b.type)) return b;
        }
        return null;
    }

    private static Box sampleTable(ByteBuffer bytes, Box movie) throws IOException {
        Box current = movie;
        for (String t : new String[]{"trak", "mdia", "minf", "stbl"}) {
            Box next = findBox(parseBoxes(bytes, current.payloadStart, current.end), t);
            if (next == null) throw new IOException("缺少 MP4 盒: " + t);
            current = next;
        }
        return current;
    }

    /** 直接映射源文件解密，避免把整条音轨读进堆（无损 flac 可达 40MB 以上）。 */
    static void decryptToFile(File source, File destination, byte[] key) throws Exception {
        try (RandomAccessFile handle = new RandomAccessFile(source, "r");
             FileChannel channel = handle.getChannel()) {
            long size = channel.size();
            if (size < 16 || size > Integer.MAX_VALUE - 8) throw new IOException("汽水音轨文件尺寸异常");
            decrypt(channel.map(FileChannel.MapMode.READ_ONLY, 0, size), destination, key);
        }
    }

    static void decryptBytesToFile(byte[] bytes, File destination, byte[] key) throws Exception {
        if (bytes == null) throw new IOException("汽水音轨解密输入无效");
        decrypt(ByteBuffer.wrap(bytes), destination, key);
    }

    private static void decrypt(ByteBuffer bytes, File destination, byte[] key) throws Exception {
        int total = bytes.limit();
        if (total < 16 || key == null || key.length != 16) {
            throw new IOException("汽水音轨解密输入无效");
        }
        List<Box> top = parseBoxes(bytes, 0, total);
        Box movie = findBox(top, "moov");
        Box media = findBox(top, "mdat");
        if (movie == null || media == null) throw new IOException("缺少 moov/mdat");

        Box table = sampleTable(bytes, movie);
        List<Box> children = parseBoxes(bytes, table.payloadStart, table.end);
        List<Box> movieChildren = parseBoxes(bytes, movie.payloadStart, movie.end);
        Box sizes = findBox(children, "stsz");
        Box description = findBox(children, "stsd");
        Box encryption = findBox(children, "senc");
        if (encryption == null) encryption = findBox(movieChildren, "senc");
        if (sizes == null || sizes.payloadLength() < 12
            || description == null || description.payloadLength() < 8
            || encryption == null || encryption.payloadLength() < 8) {
            throw new IOException("缺少加密元数据盒");
        }

        int sizeOffset = sizes.payloadStart;
        int fixedSize = (int) readUInt(bytes, sizeOffset + 4, 4);
        int sampleCount = (int) readUInt(bytes, sizeOffset + 8, 4);
        int info = encryption.payloadStart;
        long flags = readUInt(bytes, info, 4) & 0x00ff_ffffL;
        if ((flags & ~2L) != 0 || sampleCount <= 0 || sampleCount > 4_194_304
            || sampleCount != (int) readUInt(bytes, info + 4, 4)
            || (fixedSize == 0 && sampleCount > (sizes.payloadLength() - 12) / 4)) {
            throw new IOException("senc/stsz 采样数不匹配");
        }
        info += 8;

        List<Box> entries = parseBoxes(bytes, description.payloadStart + 8, description.end);
        Box entry = findBox(entries, "enca");
        if (entry == null || entry.payloadLength() < 28) throw new IOException("缺少 enca 盒");
        List<Box> entryChildren = parseBoxes(bytes, entry.payloadStart + 28, entry.end);
        Box protection = findBox(entryChildren, "sinf");
        if (protection == null) protection = findBox(children, "sinf");
        List<Box> protectionChildren = protection != null
            ? parseBoxes(bytes, protection.payloadStart, protection.end) : new ArrayList<>();
        Box formatBox = findBox(protectionChildren, "frma");
        if (formatBox == null) formatBox = findBox(entryChildren, "frma");
        byte[] original = (formatBox != null && formatBox.payloadLength() >= 4)
            ? slice(bytes, formatBox.payloadStart, formatBox.payloadStart + 4)
            : "mp4a".getBytes(StandardCharsets.ISO_8859_1);
        Box scheme = findBox(protectionChildren, "schi");
        Box trackEncryption = scheme != null
            ? findBox(parseBoxes(bytes, scheme.payloadStart, scheme.end), "tenc") : null;
        int ivLength = (trackEncryption != null && trackEncryption.payloadLength() >= 8)
            ? (bytes.get(trackEncryption.payloadStart + 7) & 0xFF) : 8;
        if ((ivLength != 8 && ivLength != 16) || sampleCount > (encryption.end - info) / ivLength) {
            throw new IOException("IV 长度异常");
        }

        File parent = destination.getParentFile();
        if (parent != null && !parent.exists()) parent.mkdirs();
        File tmp = new File(parent, destination.getName() + ".tmp." + System.nanoTime());
        SecretKeySpec secretKey = new SecretKeySpec(key, "AES");
        Cipher cipher = Cipher.getInstance("AES/CTR/NoPadding");
        try (FileOutputStream out = new FileOutputStream(tmp)) {
            writeClear(out, bytes, 0, media.payloadStart, entry.start + 4, original);
            int position = media.payloadStart;
            for (int sample = 0; sample < sampleCount; sample++) {
                int size = fixedSize > 0 ? fixedSize : (int) readUInt(bytes, sizeOffset + 12 + sample * 4, 4);
                if (size <= 0 || size > media.end - position || ivLength > encryption.end - info) {
                    throw new IOException("采样越界");
                }
                byte[] iv = new byte[16];
                bytes.get(info, iv, 0, ivLength);
                info += ivLength;
                int sampleEnd = position + size;

                cipher.init(Cipher.DECRYPT_MODE, secretKey, new IvParameterSpec(iv));
                if ((flags & 2L) == 0) {
                    byte[] plain = cipher.doFinal(slice(bytes, position, sampleEnd));
                    if (plain != null && plain.length > 0) out.write(plain);
                    position = sampleEnd;
                    continue;
                }
                if (encryption.end - info < 2) throw new IOException("子采样头不足");
                int subCount = (int) readUInt(bytes, info, 2);
                info += 2;
                if (subCount > (encryption.end - info) / 6) throw new IOException("子采样数越界");
                for (int s = 0; s < subCount; s++) {
                    int clear = (int) readUInt(bytes, info, 2);
                    int enc = (int) readUInt(bytes, info + 2, 4);
                    info += 6;
                    if (clear > sampleEnd - position || enc > sampleEnd - position - clear) {
                        throw new IOException("子采样长度越界");
                    }
                    if (clear > 0) out.write(slice(bytes, position, position + clear));
                    position += clear;
                    if (enc > 0) {
                        byte[] plain = cipher.update(slice(bytes, position, position + enc));
                        if (plain != null && plain.length > 0) out.write(plain);
                        position += enc;
                    }
                }
                byte[] rest = cipher.doFinal();
                if (rest != null && rest.length > 0) out.write(rest);
                if (sampleEnd > position) out.write(slice(bytes, position, sampleEnd));
                position = sampleEnd;
            }
            if (position != media.end || info != encryption.end) {
                throw new IOException("解密偏移未对齐");
            }
            writeClear(out, bytes, media.end, total, entry.start + 4, original);
        } catch (Exception e) {
            tmp.delete();
            throw e;
        }
        if (destination.exists()) destination.delete();
        if (!tmp.renameTo(destination)) {
            tmp.delete();
            throw new IOException("解密音轨落盘失败");
        }
    }

    private static void writeClear(FileOutputStream out, ByteBuffer bytes, int from, int to, int typeOffset, byte[] original) throws IOException {
        if (to <= from) return;
        if (typeOffset >= from && typeOffset + 4 <= to) {
            if (typeOffset > from) out.write(slice(bytes, from, typeOffset));
            out.write(original);
            if (to > typeOffset + 4) out.write(slice(bytes, typeOffset + 4, to));
        } else {
            out.write(slice(bytes, from, to));
        }
    }
}
