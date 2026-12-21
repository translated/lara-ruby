# frozen_string_literal: true

module Lara
  # Translates video transcripts and downloads them as subtitles.
  # Jobs are Lara::Models::Video; transcripts are Lara::Models::MediaTextResult.
  class VideoTranslator
    def initialize(client, s3_client = S3Client.new)
      @media = MediaTranscriptTranslator.new(client, s3_client, route: "/v2/video",
                                                                model: Lara::Models::Video)
    end

    # Uploads a video file to S3 and creates a transcript translation job.
    # @return [Lara::Models::Video]
    def upload_for_transcription(file_path:, filename:, target:, source: nil, adapt_to: nil,
                                 glossaries: nil, no_trace: false, style: nil)
      @media.create(
        "translate-transcript", file_path: file_path, filename: filename, no_trace: no_trace,
                                target: target, source: source, adapt_to: adapt_to,
                                glossaries: glossaries, style: style
      )
    end

    # Fetch video transcript translation status.
    # @return [Lara::Models::Video]
    def status(id)
      @media.status(id)
    end

    # Retrieves the translated transcript JSON.
    # @return [Lara::Models::MediaTextResult]
    def get_translated_transcript(id)
      @media.get_translated_transcript(id)
    end

    # Download translated subtitles.
    # @param output_format [String, nil] subtitle format: "srt" or "vtt".
    #   Omit it to download the default SRT.
    # @return [String] bytes
    def download(id, output_format: nil)
      @media.download(id, output_format: output_format)
    end
  end
end
