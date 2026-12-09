package com.lib.flutter_pcm_sound;

import android.os.Build;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioTrack;
import android.media.AudioAttributes;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import java.util.zip.CRC32;

import androidx.annotation.NonNull;

import java.util.Map;
import java.util.HashMap;
import java.util.List;
import java.util.ArrayList;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;

import java.io.StringWriter;
import java.io.PrintWriter;
import java.nio.ByteBuffer;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/**
 * FlutterPcmSoundPlugin implements a "one pedal" PCM sound playback mechanism.
 * Playback starts automatically when samples are fed and stops when no more samples are available.
 */
public class FlutterPcmSoundPlugin implements
    FlutterPlugin,
    MethodChannel.MethodCallHandler
{
    private static final String CHANNEL_NAME = "flutter_pcm_sound/methods";
    // One write per 20 ms of PCM. The old 200-*byte* chunk produced 240
    // blocking writes/second at 24 kHz mono, each with a full queue scan.
    private int writeBlockBytes;

    private MethodChannel mMethodChannel;
    private Handler mainThreadHandler = new Handler(Looper.getMainLooper());
    private Thread playbackThread;
    private volatile boolean mShouldCleanup = false;

    private AudioTrack mAudioTrack;
    private int mSampleRate = 24000;
    private int mNumChannels;
    private int mMinBufferSize;
    private boolean mDidSetup = false;
    private volatile boolean writeFailed;
    private volatile long playoutEndNs = 0L;
    // Enabled only by the manual, microphone-free output probe. No samples are retained.
    private volatile boolean probe;
    private final CRC32 writtenCrc = new CRC32();
    private long writtenBytes;

    private long mFeedThreshold = 8000;
    private long pendingBytes;
    private long mTotalFeeds = 0;
    private long mLastLowBufferFeed = 0;
    private long mLastZeroFeed = 0;

    // Thread-safe queue for storing audio samples
    private static final class Block {
        final ByteBuffer pcm;
        final long generation;
        Block(ByteBuffer pcm, long generation) { this.pcm = pcm; this.generation = generation; }
    }
    private volatile long generation;
    private final Object trackLock = new Object();
    private final LinkedBlockingQueue<Block> mSamples = new LinkedBlockingQueue<>();

    // Log level enum (kept for potential future use)
    private enum LogLevel {
        NONE,
        ERROR,
        STANDARD,
        VERBOSE
    }

    private LogLevel mLogLevel = LogLevel.VERBOSE;

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        BinaryMessenger messenger = binding.getBinaryMessenger();
        mMethodChannel = new MethodChannel(messenger, CHANNEL_NAME);
        mMethodChannel.setMethodCallHandler(this);
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        mMethodChannel.setMethodCallHandler(null);
        cleanup();
    }

    @Override
    @SuppressWarnings("deprecation") // Needed for compatibility with Android < 23
    public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        try {
            switch (call.method) {
                case "setLogLevel": {
                    result.success(true);
                    break;
                }
                case "setup": {
                    int sampleRate = call.argument("sample_rate");
                    mSampleRate = sampleRate;
                    mNumChannels = call.argument("num_channels");
                    int frameBytes = Math.max(2, mNumChannels * 2);
                    writeBlockBytes = Math.max(1, sampleRate / 50) * frameBytes;
                    // Lina 改动：语音通话用途。录音端开了回声消除（语音通话录音源）时，
                    // 播放也必须走通话通道，系统才知道扬声器里放的是什么、把它从
                    // 麦克风里减掉。训练与文本对话走媒体外放通道，但内容类型统一声明为 SPEECH，
                    // 避免系统按音乐（CONTENT_TYPE_MUSIC）开启多段高频动态压缩将顶置听筒推至冲程饱和而刺耳。
                    Boolean voice = call.argument("voice_communication");
                    boolean voiceCommunication = voice != null && voice;

                    // Cleanup existing resources if any
                    if (playbackThread != null) {
                        cleanup();
                    }

                    int channelConfig = (mNumChannels == 2) ?
                        AudioFormat.CHANNEL_OUT_STEREO :
                        AudioFormat.CHANNEL_OUT_MONO;

                    mMinBufferSize = AudioTrack.getMinBufferSize(
                        sampleRate, channelConfig, AudioFormat.ENCODING_PCM_16BIT);

                    if (mMinBufferSize == AudioTrack.ERROR || mMinBufferSize == AudioTrack.ERROR_BAD_VALUE) {
                        result.error("AudioTrackError", "Invalid buffer size.", null);
                        return;
                    }

                    // 千问 Live 下行按 160~200ms 网络分包实时到达，相机/姿态推理期间主线程还会有短时调度抖动；
                    // 1x mMinBufferSize（约 80ms）会导致句中与句尾频繁欠载重启产生高频爆音。分配约 640ms 环形缓冲，
                    // 打断时仍由 pause()+flush() 在毫秒级立即清空，不增加首包与打断延迟。
                    int targetBufferBytes = (sampleRate * 16 / 25) * frameBytes;
                    int trackBufferBytes = Math.max(mMinBufferSize * 6, targetBufferBytes);
                    trackBufferBytes = ((trackBufferBytes + frameBytes - 1) / frameBytes) * frameBytes;

                    if (Build.VERSION.SDK_INT >= 23) { // Android 6 (Marshmallow) and above
                        AudioTrack.Builder trackBuilder = new AudioTrack.Builder()
                            .setAudioAttributes(new AudioAttributes.Builder()
                                    .setUsage(voiceCommunication
                                            ? AudioAttributes.USAGE_VOICE_COMMUNICATION
                                            : AudioAttributes.USAGE_MEDIA)
                                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                                    .build())
                            .setAudioFormat(new AudioFormat.Builder()
                                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                                    .setSampleRate(sampleRate)
                                    .setChannelMask(channelConfig)
                                    .build())
                            .setBufferSizeInBytes(trackBufferBytes)
                            .setTransferMode(AudioTrack.MODE_STREAM);
                        if (Build.VERSION.SDK_INT >= 26) {
                            // 避免三星等系统将 USAGE_MEDIA 语音流放入 500ms+ FLAG_DEEP_BUFFER 音乐深缓冲池导致外放尾音滞后漏入麦克风。
                            trackBuilder.setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY);
                        }
                        mAudioTrack = trackBuilder.build();
                    } else {
                        mAudioTrack = new AudioTrack(
                            AudioManager.STREAM_MUSIC,
                            sampleRate,
                            channelConfig,
                            AudioFormat.ENCODING_PCM_16BIT,
                            trackBufferBytes,
                            AudioTrack.MODE_STREAM);
                    }

                    if (mAudioTrack.getState() != AudioTrack.STATE_INITIALIZED) {
                        result.error("AudioTrackError", "AudioTrack initialization failed.", null);
                        mAudioTrack.release();
                        mAudioTrack = null;
                        return;
                    }

                    // reset
                    mSamples.clear();
                    pendingBytes = 0;
                    playoutEndNs = 0L;
                    writeFailed = false;
                    synchronized (writtenCrc) { writtenCrc.reset(); writtenBytes = 0; }
                    mShouldCleanup = false;

                    // start playback thread
                    playbackThread = new Thread(this::playbackThreadLoop, "PCMPlaybackThread");
                    playbackThread.setPriority(Thread.MAX_PRIORITY);
                    playbackThread.start();

                    mDidSetup = true;

                    result.success(true);
                    break;
                }
                case "feed": {

                    // check setup (to match iOS behavior)
                    if (!mDidSetup || writeFailed) {
                        result.error("Setup", "must call setup first", null);
                        return;
                    }

                    byte[] buffer = call.argument("buffer");
                    int frameBytes = Math.max(2, mNumChannels * 2);
                    int validLength = buffer == null ? 0 : (buffer.length / frameBytes) * frameBytes;
                    if (validLength <= 0) {
                        result.success(true);
                        break;
                    }

                    // Split for better performance
                    List<ByteBuffer> chunks = split(buffer, validLength, writeBlockBytes);

                    // Push samples (increment pendingBytes before publishing blocks so the audio
                    // thread waking on the first chunk never observes a negative byte count)
                    synchronized (mSamples) {
                        pendingBytes += validLength;
                        mTotalFeeds += 1;
                        for (ByteBuffer chunk : chunks) {
                            mSamples.add(new Block(chunk, generation));
                        }
                    }

                    result.success(true);
                    break;
                }
                case "enablePlaybackProbe": {
                    probe = true;
                    result.success(true);
                    break;
                }
                case "playbackProbe": {
                    Map<String, Object> stats = new HashMap<>();
                    synchronized (writtenCrc) {
                        stats.put("writtenBytes", writtenBytes);
                        stats.put("crc32", writtenCrc.getValue());
                    }
                    AudioTrack track = mAudioTrack;
                    stats.put("playedFrames", track == null ? 0L : track.getPlaybackHeadPosition() & 0xffffffffL);
                    stats.put("writeFailed", writeFailed);
                    result.success(stats);
                    break;
                }
                case "setFeedThreshold": {
                    long feedThreshold = ((Number) call.argument("feed_threshold")).longValue();

                    synchronized (mSamples) {
                        mFeedThreshold = feedThreshold;
                    }

                    result.success(true);
                    break;
                }
                case "clear": {
                    // Serialize with the writer: a block it already took must not
                    // re-enter the hardware buffer after this clear is acknowledged.
                    if (mDidSetup) {
                        synchronized (mSamples) {
                            generation++;
                            mSamples.clear();
                            pendingBytes = 0;
                        }
                        synchronized (trackLock) {
                            playoutEndNs = 0L;
                            if (mAudioTrack != null) {
                                mAudioTrack.pause(); // flush is a no-op while playing
                                mAudioTrack.flush();
                            }
                        }
                    }
                    result.success(true);
                    break;
                }
                case "release": {
                    cleanup();
                    result.success(true);
                    break;
                }
                default:
                    result.notImplemented();
                    break;
            }


        } catch (Exception e) {
            StringWriter sw = new StringWriter();
            PrintWriter pw = new PrintWriter(sw);
            e.printStackTrace(pw);
            String stackTrace = sw.toString();
            result.error("androidException", e.toString(), stackTrace);
            return;
        }
    }

    /**
     * Cleans up resources by stopping the playback thread and releasing AudioTrack.
     */
    private void cleanup() {
        // stop playback thread
        if (playbackThread != null) {
            mShouldCleanup = true;
            playbackThread.interrupt();
            try {
                playbackThread.join();
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
            playbackThread = null;
            mDidSetup = false;
        }
    }

    /**
     * Invokes the 'OnFeedSamples' callback with the number of remaining frames.
     */
    private void invokeFeedCallback(long remainingFrames) {
        Map<String, Object> response = new HashMap<>();
        response.put("remaining_frames", remainingFrames);
        mMethodChannel.invokeMethod("OnFeedSamples", response);
    }

    /**
     * The main loop of the playback thread.
     */
    private void playbackThreadLoop() {
        android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO);

        final long bytesPerSec = Math.max(1L, (long) mSampleRate * Math.max(1, mNumChannels) * 2L);
        PcmBlockWriter.Output output = (bytes, offset, length) -> {
            int n = mAudioTrack.write(bytes, offset, length);
            if (n > 0) {
                long nowNs = System.nanoTime();
                long baseNs = Math.max(nowNs, playoutEndNs);
                playoutEndNs = baseNs + (n * 1_000_000_000L) / bytesPerSec;
                if (probe) synchronized (writtenCrc) {
                    writtenCrc.update(bytes, offset, n);
                    writtenBytes += n;
                }
            }
            return n;
        };

        while (!mShouldCleanup) {
            Block data;
            try {
                boolean wasPlaying;
                long waitMs = 260L;
                synchronized (trackLock) {
                    wasPlaying = mAudioTrack != null &&
                        mAudioTrack.getPlayState() == AudioTrack.PLAYSTATE_PLAYING;
                    if (wasPlaying) {
                        long remMs = Math.max(0L, (playoutEndNs - System.nanoTime()) / 1_000_000L);
                        // 环形缓冲内仍有已写入但未播完的语音时，必须等其将近播完再判定句末空闲，
                        // 避免逗号停顿期间（~300ms）提前触发 stop()/play() 抖动。
                        waitMs = Math.max(240L, remMs - 15L);
                    }
                }
                if (wasPlaying) {
                    data = mSamples.poll(waitMs, TimeUnit.MILLISECONDS);
                    if (data == null) {
                        synchronized (trackLock) {
                            long remMs = Math.max(0L, (playoutEndNs - System.nanoTime()) / 1_000_000L);
                            if (!mShouldCleanup &&
                                mSamples.isEmpty() &&
                                remMs <= 25L &&
                                mAudioTrack != null &&
                                mAudioTrack.getPlayState() == AudioTrack.PLAYSTATE_PLAYING) {
                                mAudioTrack.stop();
                            }
                        }
                        continue;
                    }
                } else {
                    data = mSamples.take();
                }
                synchronized (mSamples) {
                    if (data.generation == generation) pendingBytes -= data.pcm.remaining();
                }
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                continue;
            }

            // write
            try {
                synchronized (trackLock) {
                    if (data.generation != generation || mShouldCleanup || mAudioTrack == null) continue;
                    if (mAudioTrack.getPlayState() != AudioTrack.PLAYSTATE_PLAYING) {
                        mAudioTrack.play();
                    }
                    PcmBlockWriter.writeFully(data.pcm, output);
                }
            } catch (RuntimeException e) {
                writeFailed = true;
                Log.e("LinaPCM", "Output stopped before all samples were written", e);
                break;
            }

            long remainingFrames;
            long totalFeeds;
            long feedThreshold;

            // grab shared data
            synchronized (mSamples) {
                remainingFrames = Math.max(0L, pendingBytes) / (2 * mNumChannels);
                totalFeeds = mTotalFeeds;
                feedThreshold = mFeedThreshold;
            }

            if (feedThreshold >= 0) {
                // check for events
                boolean isLowBufferEvent = (remainingFrames <= feedThreshold) && (mLastLowBufferFeed != totalFeeds);
                boolean isZeroCrossingEvent = (remainingFrames == 0) && (mLastZeroFeed != totalFeeds);

                // send events
                if (isLowBufferEvent || isZeroCrossingEvent) {
                    if (isLowBufferEvent) {mLastLowBufferFeed = totalFeeds;}
                    if (isZeroCrossingEvent) {mLastZeroFeed = totalFeeds;}
                    mainThreadHandler.post(() -> invokeFeedCallback(remainingFrames));
                }
            }
        }

        synchronized (trackLock) {
            if (mAudioTrack != null) {
                if (mAudioTrack.getPlayState() != AudioTrack.PLAYSTATE_STOPPED) {
                    mAudioTrack.pause();
                }
                mAudioTrack.flush();
                mAudioTrack.release();
                mAudioTrack = null;
            }
        }
    }


    private List<ByteBuffer> split(byte[] buffer, int validLength, int maxSize) {
        List<ByteBuffer> chunks = new ArrayList<>();
        int offset = 0;
        while (offset < validLength) {
            int length = Math.min(validLength - offset, maxSize);
            ByteBuffer b = ByteBuffer.wrap(buffer, offset, length);
            chunks.add(b);
            offset += length;
        }
        return chunks;
    }
}
