# frozen_string_literal: true

module Lara
  # @api private
  # Shared job flow for AudioTranslator and VideoTranslator. It holds the API route
  # and the job model, so neither depends on instance variables of the public translators.
  class MediaTranscriptTranslator
    ALLOWED_PARAMS = %i[
      id
      status
      target
      filename
      source
      created_at
      updated_at
      options
      translated_seconds
      total_seconds
      error_reason
    ].freeze

    # @param route [String] API path prefix for the jobs, e.g. "/v2/audio".
    # @param model [Class] job model built from responses, e.g. Lara::Models::Audio.
    def initialize(client, s3_client, route:, model:)
      @client = client
      @s3 = s3_client
      @route = route
      @model = model
    end

    # Uploads a file to S3 and creates a job at "#{route}/#{endpoint}".
    # @return [Object] an instance of the job model
    def create(endpoint, file_path:, filename:, no_trace:, **body)
      response_data = @client.get("#{@route}/upload-url", params: { filename: filename })
      url = response_data["url"]
      fields = response_data["fields"]

      @s3.upload(url: url, fields: fields, io: file_path)

      headers = {}
      headers["X-No-Trace"] = "true" if no_trace

      body = { s3key: fields["key"], **body }.compact
      build(@client.post("#{@route}/#{endpoint}", body: body, headers: headers))
    end

    # @return [Object] an instance of the job model
    def status(id)
      build(@client.get("#{@route}/#{id}"))
    end

    # @return [String] bytes
    def download(id, output_format: nil)
      params = {}
      params[:output_format] = output_format if output_format
      url = @client.get("#{@route}/#{id}/download-url", params: params)["url"]
      @s3.download(url: url)
    end

    # @return [Lara::Models::MediaTextResult]
    def get_translated_transcript(id)
      response = @client.get("#{@route}/#{id}/translated-transcript")
      Lara::Models::MediaTextResult.new(
        id: response["id"],
        source: response["source"],
        target: response["target"],
        filename: response["filename"],
        duration: response["duration"],
        text: response["text"],
        translation: response["translation"],
        segments: response["segments"]
      )
    end

    private

    def build(response)
      @model.new(**response.transform_keys(&:to_sym).slice(*ALLOWED_PARAMS))
    end
  end

  private_constant :MediaTranscriptTranslator
end
