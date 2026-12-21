# frozen_string_literal: true

require_relative "media_transcript_translator"

module Lara
  class AudioTranslator
    ALLOWED_AUDIO_PARAMS = MediaTranscriptTranslator::ALLOWED_PARAMS

    def initialize(client, s3_client = S3Client.new)
      @client = client
      @s3 = s3_client
      @polling_interval = 2
    end

    # Uploads an audio file to S3 and creates a translation job.
    # @return [Lara::Models::Audio]
    def upload(file_path:, filename:, target:, source: nil, adapt_to: nil, glossaries: nil,
               no_trace: false, style: nil, voice_gender: nil, voice_cloning: nil)
      media_transcript_translator.create(
        "translate", file_path: file_path, filename: filename, no_trace: no_trace,
                     target: target, source: source, adapt_to: adapt_to, glossaries: glossaries,
                     style: style, voice_cloning: voice_cloning, voice_gender: voice_gender
      )
    end

    # Fetch audio translation status.
    # @return [Lara::Models::Audio]
    def status(id)
      media_transcript_translator.status(id)
    end

    # Download translated audio bytes, or subtitles for a transcript job.
    # @param output_format [String, nil] subtitle format for a transcript job: "srt" or "vtt".
    #   Omit it to download the dubbed audio, or the default SRT for transcripts.
    # @return [String] bytes
    def download(id, output_format: nil)
      media_transcript_translator.download(id, output_format: output_format)
    end

    # Translates an audio file end-to-end
    # @return [String] translated audio bytes
    def translate(file_path:, filename:, target:, source: nil, adapt_to: nil, glossaries: nil,
                  no_trace: false, style: nil, voice_gender: nil, voice_cloning: nil)
      audio = upload(file_path: file_path, filename: filename, target: target, source: source,
                     adapt_to: adapt_to, glossaries: glossaries, no_trace: no_trace, style: style,
                     voice_gender: voice_gender, voice_cloning: voice_cloning)

      max_wait_time = 60 * 15 # 15 minutes
      start = Time.now

      loop do |_|
        current = status(audio.id)

        case current.status
        when Lara::Models::AudioStatus::TRANSLATED
          return download(current.id)
        when Lara::Models::AudioStatus::ERROR
          raise Lara::LaraApiError.new(500, "AudioError",
                                       current.error_reason || "Unknown error")
        end

        raise Timeout::Error if Time.now - start > max_wait_time

        sleep @polling_interval
      end
    end

    # Uploads an audio file to S3 and creates a transcript translation job.
    # @return [Lara::Models::Audio]
    def upload_for_transcription(file_path:, filename:, target:, source: nil, adapt_to: nil, glossaries: nil,
                                 no_trace: false, style: nil)
      media_transcript_translator.create(
        "translate-transcript", file_path: file_path, filename: filename, no_trace: no_trace,
                                target: target, source: source, adapt_to: adapt_to,
                                glossaries: glossaries, style: style
      )
    end

    # Retrieves the translated transcript JSON.
    # @return [Lara::Models::AudioTextResult]
    def get_translated_transcript(id)
      media_transcript_translator.get_translated_transcript(id)
    end

    # Translates an audio transcript end-to-end
    # @return [Lara::Models::AudioTextResult]
    def translate_transcript(file_path:, filename:, target:, source: nil, adapt_to: nil, glossaries: nil,
                             no_trace: false, style: nil)
      audio = upload_for_transcription(file_path: file_path, filename: filename, target: target, source: source,
                                       adapt_to: adapt_to, glossaries: glossaries, no_trace: no_trace, style: style)

      max_wait_time = 60 * 15 # 15 minutes
      start = Time.now

      loop do |_|
        current = status(audio.id)

        case current.status
        when Lara::Models::AudioStatus::TRANSLATED
          return get_translated_transcript(current.id)
        when Lara::Models::AudioStatus::ERROR
          raise Lara::LaraApiError.new(500, "AudioError",
                                       current.error_reason || "Unknown error")
        end

        raise Timeout::Error if Time.now - start > max_wait_time

        sleep @polling_interval
      end
    end

    private

    # Built per call from @client and @s3, so subclass state cannot redirect audio requests.
    def media_transcript_translator
      MediaTranscriptTranslator.new(@client, @s3, route: "/v2/audio", model: Lara::Models::Audio)
    end
  end
end
