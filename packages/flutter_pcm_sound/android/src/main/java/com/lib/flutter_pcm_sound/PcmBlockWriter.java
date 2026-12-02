package com.lib.flutter_pcm_sound;

import java.nio.ByteBuffer;

/** A blocking write may accept only a prefix. Never skip ahead to the next chunk. */
final class PcmBlockWriter {
    interface Output { int write(byte[] bytes, int offset, int length); }
    static void writeFully(ByteBuffer chunk, Output out) {
        int stalls = 0;
        while (chunk.hasRemaining()) {
            int n = out.write(chunk.array(), chunk.arrayOffset() + chunk.position(), chunk.remaining());
            if (n == 0 && ++stalls <= 3) continue;
            if (n <= 0 || n > chunk.remaining()) throw new IllegalStateException("AudioTrack.write=" + n);
            chunk.position(chunk.position() + n);
            stalls = 0;
        }
    }
}
