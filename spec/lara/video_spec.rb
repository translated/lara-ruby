# frozen_string_literal: true

require "tempfile"
require "spec_helper"

RSpec.describe Lara::VideoTranslator do
  let(:base_url) { Lara::Client::DEFAULT_BASE_URL }
  let(:credentials) { Lara::Credentials.new("test-id", "test-secret") }
  let(:client) { Lara::Client.new(credentials, base_url: base_url) }
  let(:s3_double) do
    double("S3Client").tap do |s3|
      allow(s3).to receive(:upload).and_return(nil)
      allow(s3).to receive(:download).and_return("subtitle bytes")
    end
  end
  let(:video) { described_class.new(client, s3_double) }

  let(:video_id) { "aud_4Ef5Gh6Ij7Kl8Mn9Op0Qr" }

  def video_content
    api_content_fixture("audio").merge("filename" => "test.mp4")
  end

  def transcript_content
    {
      "id" => video_id,
      "source" => "en-US",
      "target" => "de-DE",
      "filename" => "test.mp4",
      "duration" => 12.5,
      "text" => "Hello world",
      "translation" => "Hallo Welt",
      "segments" => [
        { "id" => 1, "start" => 0.0, "end" => 2.5, "text" => "Hello world",
          "translation" => "Hallo Welt" }
      ]
    }
  end

  describe "#upload_for_transcription" do
    it "fetches /v2/video/upload-url, uploads to S3, posts /v2/video/translate-transcript" do
      upload_url_response = { "url" => "https://s3-fake.example.com/upload", "fields" => { "key" => "s3key-1" } }
      stub_request(:get, "#{base_url}/v2/video/upload-url")
        .with(query: { "filename" => "test.mp4" })
        .to_return(
          status: 200,
          body: upload_url_response.to_json,
          headers: { "Content-Type" => "application/json" }
        )
      stub_request(:post, "#{base_url}/v2/video/translate-transcript").to_return(
        status: 200,
        body: video_content.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      Tempfile.create(["video", ".mp4"]) do |f|
        f.write("video content")
        f.rewind
        result = video.upload_for_transcription(
          file_path: f.path, filename: "test.mp4", target: "de-DE", source: "en-US", style: "fluid",
          adapt_to: ["mem_1"], glossaries: ["gls_1"]
        )
        expect(result).to be_a(Lara::Models::Video)
        expect(result.id).to eq(video_id)
        expect(result.filename).to eq("test.mp4")
        expect(s3_double).to have_received(:upload)
          .with(url: upload_url_response["url"], fields: upload_url_response["fields"], io: f.path)
        expect(WebMock).to(have_requested(:post, "#{base_url}/v2/video/translate-transcript")
          .with do |req|
            expect(JSON.parse(req.body)).to eq(
              "s3key" => "s3key-1", "target" => "de-DE", "source" => "en-US", "style" => "fluid",
              "adapt_to" => ["mem_1"], "glossaries" => ["gls_1"]
            )
            true
          end)
      end
    end

    it "sends X-No-Trace when no_trace true" do
      upload_url_response = { "url" => "https://s3-fake.example.com/upload", "fields" => { "key" => "k1" } }
      stub_request(:get, "#{base_url}/v2/video/upload-url")
        .with(query: hash_including({}))
        .to_return(
          status: 200,
          body: upload_url_response.to_json,
          headers: { "Content-Type" => "application/json" }
        )
      stub_request(:post, "#{base_url}/v2/video/translate-transcript").to_return(
        status: 200,
        body: video_content.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      Tempfile.create(["video", ".mp4"]) do |f|
        f.rewind
        video.upload_for_transcription(file_path: f.path, filename: "x.mp4", target: "it",
                                       no_trace: true)
        expect(WebMock).to have_requested(:post, "#{base_url}/v2/video/translate-transcript")
          .with(headers: { "X-No-Trace" => "true" })
      end
    end

    it "raises LaraApiError when translate-transcript fails" do
      upload_url_response = { "url" => "https://s3-fake.example.com/upload", "fields" => { "key" => "k1" } }
      stub_request(:get, "#{base_url}/v2/video/upload-url")
        .with(query: hash_including({}))
        .to_return(
          status: 200,
          body: upload_url_response.to_json,
          headers: { "Content-Type" => "application/json" }
        )
      stub_request(:post, "#{base_url}/v2/video/translate-transcript").to_return(
        status: 400,
        body: { "type" => "ValidationError",
                "message" => "Unsupported file extension for this media endpoint" }.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      Tempfile.create(["video", ".mp4"]) do |f|
        f.rewind
        upload = lambda do
          video.upload_for_transcription(file_path: f.path, filename: "x.mp4", target: "it")
        end
        expect(&upload).to raise_error(Lara::LaraApiError, /Unsupported file extension/) do |e|
          expect(e.status_code).to eq(400)
        end
      end
    end
  end

  describe "#status" do
    it "GETs /v2/video/{id} and returns Video" do
      stub_request(:get, "#{base_url}/v2/video/#{video_id}").to_return(
        status: 200,
        body: video_content.merge("status" => "translating").to_json,
        headers: { "Content-Type" => "application/json" }
      )
      result = video.status(video_id)
      expect(result).to be_a(Lara::Models::Video)
      expect(result.id).to eq(video_id)
      expect(result.status).to eq(Lara::Models::AudioStatus::TRANSLATING)
    end
  end

  describe "#get_translated_transcript" do
    it "GETs /v2/video/{id}/translated-transcript and returns MediaTextResult" do
      stub_request(:get, "#{base_url}/v2/video/#{video_id}/translated-transcript").to_return(
        status: 200,
        body: transcript_content.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      result = video.get_translated_transcript(video_id)
      expect(result).to be_a(Lara::Models::MediaTextResult)
      expect(result.filename).to eq("test.mp4")
      expect(result.translation).to eq("Hallo Welt")
      expect(result.segments.length).to eq(1)
      expect(result.segments.first).to be_a(Lara::Models::MediaTextSegment)
      expect(result.segments.first.end).to eq(2.5)
      expect(WebMock).to have_requested(:get,
                                        "#{base_url}/v2/video/#{video_id}/translated-transcript")
        .with(query: {})
    end
  end

  describe "#download" do
    it "sends no output_format query when omitted" do
      download_url = "https://s3-fake.example.com/download/#{video_id}.srt"
      stub_request(:get, "#{base_url}/v2/video/#{video_id}/download-url").to_return(
        status: 200,
        body: { "url" => download_url }.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      result = video.download(video_id)
      expect(result).to eq("subtitle bytes")
      expect(WebMock).to(have_requested(:get, "#{base_url}/v2/video/#{video_id}/download-url")
        .with { |req| req.uri.query.nil? })
      expect(s3_double).to have_received(:download).with(url: download_url)
    end

    %w[srt vtt].each do |format|
      it "sends output_format=#{format} and downloads the signed URL verbatim" do
        download_url = "https://s3-fake.example.com/download/#{video_id}.#{format}" \
                       "?X-Amz-Signature=abc%2Fdef&X-Amz-Expires=3600"
        stub_request(:get, "#{base_url}/v2/video/#{video_id}/download-url")
          .with(query: { "output_format" => format })
          .to_return(
            status: 200,
            body: { "url" => download_url }.to_json,
            headers: { "Content-Type" => "application/json" }
          )
        result = video.download(video_id, output_format: format)
        expect(result).to eq("subtitle bytes")
        expect(WebMock).to have_requested(:get, "#{base_url}/v2/video/#{video_id}/download-url")
          .with(query: { "output_format" => format }).once
        expect(s3_double).to have_received(:download).with(url: download_url)
      end
    end

    it "fetches the returned signed URL and returns the original bytes as a binary String" do
      signed_url = "https://s3-fake.example.com/download/#{video_id}.vtt" \
                   "?X-Amz-Signature=abc%2Fdef&X-Amz-Expires=3600"
      bytes = "WEBVTT\n\n00:00.000 --> 00:02.500\nHallo Welt \xC3\xA4\n".b
      stub_request(:get, "#{base_url}/v2/video/#{video_id}/download-url")
        .with(query: { "output_format" => "vtt" })
        .to_return(
          status: 200,
          body: { "url" => signed_url }.to_json,
          headers: { "Content-Type" => "application/json" }
        )
      stub_request(:get, signed_url).to_return(status: 200, body: bytes)

      result = described_class.new(client).download(video_id, output_format: "vtt")

      expect(result).to eq(bytes)
      expect(result.encoding).to eq(Encoding::BINARY)
      expect(WebMock).to have_requested(:get, signed_url).once
    end

    it "raises LaraApiError on a 400 from download-url without fetching the signed URL" do
      stub_request(:get, "#{base_url}/v2/video/#{video_id}/download-url")
        .with(query: { "output_format" => "vtt" })
        .to_return(
          status: 400,
          body: { "type" => "ValidationError",
                  "message" => "Subtitle output_format must be srt or vtt" }.to_json,
          headers: { "Content-Type" => "application/json" }
        )
      expect { video.download(video_id, output_format: "vtt") }
        .to raise_error(Lara::LaraApiError, /Subtitle output_format/) { |e| expect(e.status_code).to eq(400) }
      expect(s3_double).not_to have_received(:download)
    end
  end
end
