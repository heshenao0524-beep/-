package com.lib.flutter_pcm_sound;

import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.util.Arrays;

/** Host JVM test: no Android or audio permissions required. */
public class PcmBlockWriterTest {
    public static void main(String[] args) {
        byte[] pcm = {9, 8, 7, 6, 5, 4, 3, 2, 1};
        ByteBuffer chunk = ByteBuffer.wrap(pcm, 2, 5).slice();
        int[] calls = {0};
        ByteArrayOutputStream accepted = new ByteArrayOutputStream();
        PcmBlockWriter.writeFully(chunk, (bytes, off, len) -> {
            if (calls[0]++ == 1) return 0;
            int n = Math.min(2, len);
            accepted.write(bytes, off, n);
            return n;
        });
        if (!Arrays.equals(accepted.toByteArray(), new byte[]{7,6,5,4,3})) throw new AssertionError("offset/ordering");
        for (int bad : new int[]{0,-6,20}) {
            ByteBuffer b = ByteBuffer.wrap(new byte[4]);
            try {
                PcmBlockWriter.writeFully(b, (bytes, off, len) -> bad);
                throw new AssertionError("no failure: " + bad);
            } catch (IllegalStateException expected) {
                if (b.position() != 0) throw new AssertionError("false delivery");
            }
        }
        System.out.println("PCM partial/offset/zero/error checks passed");
    }
}
