package com.utuvo.type

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import java.io.ByteArrayOutputStream
import java.io.File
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

    fun encode(samples: FloatArray, sampleRate: Int = CloudASR.SAMPLE_RATE): EncodedAudio {
        val wav = CloudASR.wav(samples, sampleRate)
        if (samples.size < (sampleRate * MIN_COMPRESS_SECONDS).toInt()) {
            return EncodedAudio(wav, "audio.wav", "audio/wav", compressed = false)
        }
        val m4a = runCatching { encodeAacM4a(samples, sampleRate) }.getOrNull()
        if (m4a != null && m4a.isNotEmpty() && m4a.size < wav.size) {
            return EncodedAudio(m4a, "audio.m4a", "audio/mp4", compressed = true)
        }
        return EncodedAudio(wav, "audio.wav", "audio/wav", compressed = false)
    }

    private fun encodeAacM4a(samples: FloatArray, sampleRate: Int): ByteArray? {
        val pcm = floatToPcm16Le(samples)
        val tempFile = File.createTempFile("utuvo-cloud-asr-", ".m4a")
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

            muxer = MediaMuxer(tempFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            val bufferInfo = MediaCodec.BufferInfo()
            var offset = 0
            var inputDone = false
            var outputDone = false
            var totalSamplesFed = 0L

            while (!outputDone) {
                if (!inputDone) {
                    val inputIndex = codec.dequeueInputBuffer(TIMEOUT_US)
                    if (inputIndex >= 0) {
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
            return tempFile.readBytes()
        } finally {
            runCatching {
                if (muxerStarted) muxer?.stop()
                muxer?.release()
            }
            runCatching {
                codec?.stop()
                codec?.release()
            }
            tempFile.delete()
        }
    }

    private fun floatToPcm16Le(samples: FloatArray): ByteArray {
        val out = ByteArrayOutputStream(samples.size * 2)
        val scratch = ByteBuffer.allocate(2).order(ByteOrder.LITTLE_ENDIAN)
        for (sample in samples) {
            val clamped = sample.coerceIn(-1f, 1f)
            val pcm = (clamped * 32767f).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
            scratch.clear()
            scratch.putShort(pcm)
            out.write(scratch.array())
        }
        return out.toByteArray()
    }
}
