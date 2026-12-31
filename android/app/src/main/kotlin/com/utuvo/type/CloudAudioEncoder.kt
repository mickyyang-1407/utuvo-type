package com.utuvo.type

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Build
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.io.FileDescriptor
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * 雲端語音壓縮編碼（對齊 Mac／iOS `CloudAudioEncoder`）：
 * 16 kHz 單聲道錄音 ≥ 2.0 秒時，優先透過 MediaCodec + MediaMuxer 編為 32 kbps AAC-LC `.m4a`（`audio/mp4`）；
 * 短片段或系統編碼器不支援時自動回退 WAV。
 */
object CloudAudioEncoder {
    data class EncodedAudio(
        val bytes: ByteArray,
        val filename: String,
        val mimeType: String,
        val compressed: Boolean
    )

    private const val MIN_COMPRESS_SECONDS = 2.0
    private const val AAC_BIT_RATE = 32_000
    private const val TIMEOUT_US = 10_000L

    fun encode(samples: FloatArray, sampleRate: Int = CloudASR.SAMPLE_RATE, deadlineNanos: Long? = null): EncodedAudio {
        val wav by lazy { CloudASR.wav(samples, sampleRate) }
        if (samples.size < (sampleRate * MIN_COMPRESS_SECONDS).toInt()) {
            return EncodedAudio(wav, "audio.wav", "audio/wav", compressed = false)
        }
        // 編碼及傳送共用原來的總時限。保留至少一半給傳送，編碼太慢就改送完整WAV。
        val now = System.nanoTime()
        val stopAt = deadlineNanos?.let { now + (it - now) / 2 } ?: Long.MAX_VALUE
        val m4a = runCatching { encodeAacM4a(samples, sampleRate, stopAt) }.getOrNull()
        if (m4a != null && m4a.isNotEmpty() && m4a.size < 44 + 2 * samples.size) {
            return EncodedAudio(m4a, "audio.m4a", "audio/mp4", compressed = true)
        }
        return EncodedAudio(wav, "audio.wav", "audio/wav", compressed = false)
    }

    private const val PREFIX = "utuvo-cloud-asr-"
    private const val SUFFIX = ".m4a"

    /** 舊版在編碼期間被系統終止時可能留下錄音。只清本功能的暫存，下一次開啟再試失敗的檔案。 */
    internal fun removeOrphans(cacheDir: File) {
        cacheDir.listFiles { _, name -> name.startsWith(PREFIX) && name.endsWith(SUFFIX) }
            ?.forEach { if (it.isFile) it.delete() }
    }

    private fun encodeAacM4a(samples: FloatArray, sampleRate: Int, stopAt: Long): ByteArray? {
        val pcm = floatToPcm16Le(samples)
        if (Build.VERSION.SDK_INT >= 30) {
            // 不在快取資料夾建立錄音。程序中止時，最後一個描述符關閉就會回收記憶體。
            val fd = Os.memfd_create("utuvo-asr", OsConstants.MFD_CLOEXEC)
            return try { encodeTo(fd, pcm, sampleRate, stopAt) } finally { Os.close(fd) }
        }
        // Android 10尚無memfd_create公開介面。空檔先解除連結，確認沒有檔名才寫入。
        val file = File.createTempFile(PREFIX, SUFFIX)
        try {
            return RandomAccessFile(file, "rw").use { output ->
                if (!file.delete() || Os.fstat(output.fd).st_nlink != 0L) return null
                encodeTo(output.fd, pcm, sampleRate, stopAt)
            }
        } finally {
            file.delete()
        }
    }

    private fun encodeTo(output: FileDescriptor, pcm: ByteArray, sampleRate: Int, stopAt: Long): ByteArray? {
        var codec: MediaCodec? = null
        var muxer: MediaMuxer? = null
        var muxerStarted = false
        var trackIndex = -1
        try {
            val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, sampleRate, 1).apply {
                setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                setInteger(MediaFormat.KEY_BIT_RATE, AAC_BIT_RATE)
                setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16_384)
            }
            codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            codec.start()

            muxer = MediaMuxer(output, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            val bufferInfo = MediaCodec.BufferInfo()
            var offset = 0
            var inputDone = false
            var outputDone = false
            var totalSamplesFed = 0L

            var lastProgress = System.nanoTime()
            while (!outputDone) {
                val now = System.nanoTime()
                if (Thread.currentThread().isInterrupted || now >= stopAt || now - lastProgress > 1_000_000_000L) return null
                if (!inputDone) {
                    // 一批PCM會產生多個AAC封包，先取走輸出才會有新輸入空間。只在輸出端等待。
                    val inputIndex = codec.dequeueInputBuffer(0)
                    if (inputIndex >= 0) {
                        lastProgress = System.nanoTime()
                        val inputBuffer = codec.getInputBuffer(inputIndex)
                        if (offset >= pcm.size) {
                            val ptsUs = (totalSamplesFed * 1_000_000L) / sampleRate
                            codec.queueInputBuffer(inputIndex, 0, 0, ptsUs, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else if (inputBuffer != null) {
                            inputBuffer.clear()
                            val chunkSize = minOf(inputBuffer.remaining(), pcm.size - offset)
                            inputBuffer.put(pcm, offset, chunkSize)
                            val ptsUs = (totalSamplesFed * 1_000_000L) / sampleRate
                            codec.queueInputBuffer(inputIndex, 0, chunkSize, ptsUs, 0)
                            offset += chunkSize
                            totalSamplesFed += (chunkSize / 2)
                        }
                    }
                }

                val outputIndex = codec.dequeueOutputBuffer(bufferInfo, TIMEOUT_US)
                when {
                    outputIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        if (muxerStarted) return null
                        trackIndex = muxer.addTrack(codec.outputFormat)
                        muxer.start()
                        muxerStarted = true
                    }
                    outputIndex >= 0 -> {
                        lastProgress = System.nanoTime()
                        val encodedBuffer = codec.getOutputBuffer(outputIndex)
                        if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0 && bufferInfo.size > 0 && muxerStarted && encodedBuffer != null) {
                            encodedBuffer.position(bufferInfo.offset)
                            encodedBuffer.limit(bufferInfo.offset + bufferInfo.size)
                            muxer.writeSampleData(trackIndex, encodedBuffer, bufferInfo)
                        }
                        codec.releaseOutputBuffer(outputIndex, false)
                        if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            outputDone = true
                        }
                    }
                }
            }

            muxer.stop()
            muxer.release()
            muxer = null
            muxerStarted = false
            codec.stop()
            codec.release()
            codec = null
            val size = Os.fstat(output).st_size
            if (size <= 0 || size >= 44L + pcm.size) return null
            val encoded = ByteArray(size.toInt())
            var offsetRead = 0
            while (offsetRead < encoded.size) {
                val read = Os.pread(output, encoded, offsetRead, encoded.size - offsetRead, offsetRead.toLong())
                if (read <= 0) return null
                offsetRead += read
            }
            return encoded
        } finally {
            if (muxerStarted) runCatching { muxer?.stop() }
            runCatching { muxer?.release() }
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
        }
    }

    private fun floatToPcm16Le(samples: FloatArray): ByteArray {
        val pcm = ByteBuffer.allocate(samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
        for (sample in samples) pcm.putShort((sample.coerceIn(-1f, 1f) * 32767f).toInt().toShort())
        return pcm.array()
    }
}
