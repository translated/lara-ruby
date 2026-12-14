# frozen_string_literal: true

require "tempfile"
require "spec_helper"

RSpec.describe Lara::Images do
  let(:base_url) { Lara::Client::DEFAULT_BASE_URL }
  let(:credentials) { Lara::Credentials.new("test-id", "test-secret") }
  let(:client) { Lara::Client.new(credentials, base_url: base_url) }
  let(:images) { described_class.new(client) }

  describe "#translate" do
    it "posts image as multipart and returns raw binary response" do
      stub_request(:post, "#{base_url}/v2/images/translate").to_return(
        status: 200,
        body: "translated-image-bytes",
        headers: { "Content-Type" => "image/png" }
      )
      Tempfile.create(["img", ".png"]) do |f|
        f.write("PNG image data")
        f.rewind
        result = images.translate(file_path: f.path, target: "it")
        expect(result).to eq("translated-image-bytes")
      end
    end

    it "sends X-No-Trace when no_trace true" do
      stub_request(:post, "#{base_url}/v2/images/translate").to_return(
        status: 200,
        body: "bytes",
        headers: { "Content-Type" => "image/png" }
      )
      Tempfile.create(["img", ".png"]) do |f|
        f.rewind
        images.translate(file_path: f.path, target: "it", no_trace: true)
        expect(WebMock).to have_requested(:post,
                                          "#{base_url}/v2/images/translate").with(headers: { "X-No-Trace" => "true" })
      end
    end

    it "sends model param when model is provided" do
      stub_request(:post, "#{base_url}/v2/images/translate").to_return(
        status: 200,
        body: "bytes",
        headers: { "Content-Type" => "image/png" }
      )
      Tempfile.create(["img", ".png"]) do |f|
        f.rewind
        images.translate(file_path: f.path, target: "it", model: Lara::Models::ImageTranslationModel::GENERATIVE)
        expect(WebMock).to(have_requested(:post, "#{base_url}/v2/images/translate").with do |req|
          req.body.include?("generative")
        end)
      end
    end

    it "falls back to text_removal when model is not provided (backward compat)" do
      stub_request(:post, "#{base_url}/v2/images/translate").to_return(
        status: 200,
        body: "bytes",
        headers: { "Content-Type" => "image/png" }
      )
      Tempfile.create(["img", ".png"]) do |f|
        f.rewind
        images.translate(file_path: f.path, target: "it", text_removal: "inpainting")
        expect(WebMock).to(have_requested(:post, "#{base_url}/v2/images/translate").with do |req|
          req.body.include?("inpainting")
        end)
      end
    end

    it "prefers model over text_removal when both are provided" do
      stub_request(:post, "#{base_url}/v2/images/translate").to_return(
        status: 200,
        body: "bytes",
        headers: { "Content-Type" => "image/png" }
      )
      Tempfile.create(["img", ".png"]) do |f|
        f.rewind
        images.translate(file_path: f.path, target: "it",
                         model: Lara::Models::ImageTranslationModel::GENERATIVE_FAST,
                         text_removal: "overlay")
        expect(WebMock).to(have_requested(:post, "#{base_url}/v2/images/translate").with do |req|
          req.body.include?("generative_fast")
        end)
      end
    end
  end

  describe "#translate_text" do
    it "returns ImageTextResult with paragraphs" do
      response_content = {
        "sourceLanguage" => "en",
        "paragraphs" => [
          { "text" => "Hello", "translation" => "Ciao" },
          { "text" => "World", "translation" => "Mondo" }
        ]
      }
      stub_request(:post, "#{base_url}/v2/images/translate-text").to_return(
        status: 200,
        body: response_content.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      Tempfile.create(["img", ".jpg"]) do |f|
        f.write("JPEG image data")
        f.rewind
        result = images.translate_text(file_path: f.path, target: "it")
        expect(result).to be_a(Lara::Models::ImageTextResult)
        expect(result.source_language).to eq("en")
        expect(result.paragraphs.size).to eq(2)
        expect(result.paragraphs.first.text).to eq("Hello")
        expect(result.paragraphs.first.translation).to eq("Ciao")
      end
    end

    it "parses paragraphs with matches" do
      response_content = {
        "sourceLanguage" => "en",
        "paragraphs" => [
          {
            "text" => "Hello",
            "translation" => "Ciao",
            "adaptedToMatches" => [
              { "memory" => "mem_1", "language" => "it", "sentence" => "Hello",
                "translation" => "Ciao" }
            ],
            "glossariesMatches" => [
              { "glossary" => "gls_1", "language" => "it", "term" => "Hello",
                "translation" => "Ciao" }
            ]
          }
        ]
      }
      stub_request(:post, "#{base_url}/v2/images/translate-text").to_return(
        status: 200,
        body: response_content.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      Tempfile.create(["img", ".jpg"]) do |f|
        f.rewind
        result = images.translate_text(file_path: f.path, target: "it")
        paragraph = result.paragraphs.first
        expect(paragraph.adapted_to_matches.size).to eq(1)
        expect(paragraph.adapted_to_matches.first).to be_a(Lara::Models::NGMemoryMatch)
        expect(paragraph.glossaries_matches.size).to eq(1)
        expect(paragraph.glossaries_matches.first).to be_a(Lara::Models::NGGlossaryMatch)
      end
    end
  end

  describe "reasoning options" do
    def multipart_field(body, name)
      body[/name="#{name}"\r\n(?:[^\r\n]+\r\n)*\r\n([^\r]*)\r\n/, 1]
    end

    def sent_multipart_body(path)
      body = nil
      expect(WebMock).to(have_requested(:post, "#{base_url}#{path}").with { |req| body = req.body })
      body
    end

    # Matches only effort without reasoning, so the spec fails if the SDK drops the effort.
    def stub_reasoning_error(path)
      stub_request(:post, "#{base_url}#{path}").with do |req|
        multipart_field(req.body, "reasoning_effort") == "low" &&
          multipart_field(req.body, "reasoning").nil?
      end.to_return(
        status: 400,
        body: { "type" => "ValidationError", "message" => "reasoning_effort requires reasoning" }
          .to_json,
        headers: { "Content-Type" => "application/json" }
      )
    end

    shared_examples "an image endpoint with reasoning" do |path, preserved_field, preserved_value|
      def send_request(**options)
        stub_endpoint
        Tempfile.create(["img", ".png"]) { |f| perform(f.path, **options) }
      end

      it "omits reasoning and reasoning_effort when unset" do
        send_request
        body = sent_multipart_body(path)
        expect(multipart_field(body, "reasoning")).to be_nil
        expect(multipart_field(body, "reasoning_effort")).to be_nil
        expect(multipart_field(body, preserved_field)).to eq(preserved_value)
      end

      it "sends an explicit false reasoning as lowercase text" do
        send_request(reasoning: false)
        body = sent_multipart_body(path)
        expect(multipart_field(body, "reasoning")).to eq("false")
        expect(multipart_field(body, "reasoning_effort")).to be_nil
      end

      it "sends reasoning without effort to use the server default" do
        send_request(reasoning: true)
        body = sent_multipart_body(path)
        expect(multipart_field(body, "reasoning")).to eq("true")
        expect(multipart_field(body, "reasoning_effort")).to be_nil
      end

      %w[low medium high].each do |effort|
        it "sends reasoning_effort #{effort} as a plain string" do
          send_request(reasoning: true, reasoning_effort: effort)
          body = sent_multipart_body(path)
          expect(multipart_field(body, "reasoning")).to eq("true")
          expect(multipart_field(body, "reasoning_effort")).to eq(effort)
          expect(multipart_field(body, preserved_field)).to eq(preserved_value)
        end
      end

      [{}, { read_timeout: 15 }].each do |client_options|
        context "with client options #{client_options}" do
          let(:client) { Lara::Client.new(credentials, base_url: base_url, **client_options) }

          it "waits for a reasoning response unless a read timeout is configured" do
            transport = nil
            allow(Net::HTTP).to receive(:new).and_wrap_original do |new_http, *args|
              transport = new_http.call(*args)
            end
            default_timeout = Net::HTTP.new("localhost").read_timeout

            [[true, 32 * 60], [false, default_timeout]].each do |reasoning, expected|
              send_request(reasoning: reasoning)
              expect(transport.read_timeout).to eq(client_options.fetch(:read_timeout, expected))
            end
          end
        end
      end

      it "raises LaraApiError when the API rejects effort without reasoning" do
        stub_reasoning_error(path)
        Tempfile.create(["img", ".png"]) do |f|
          expect { perform(f.path, reasoning_effort: "low") }
            .to raise_error(Lara::LaraApiError) { |e| expect(e.status_code).to eq(400) }
        end
      end
    end

    describe "#translate" do
      def stub_endpoint
        stub_request(:post, "#{base_url}/v2/images/translate")
          .to_return(status: 200, body: "bytes", headers: { "Content-Type" => "image/png" })
      end

      def perform(file_path, **options)
        images.translate(file_path: file_path, target: "it", model: "generative", **options)
      end

      it_behaves_like "an image endpoint with reasoning",
                      "/v2/images/translate", "model", "generative"
    end

    describe "#translate_text" do
      def stub_endpoint
        stub_request(:post, "#{base_url}/v2/images/translate-text").to_return(
          status: 200,
          body: { "source_language" => "en", "paragraphs" => [] }.to_json,
          headers: { "Content-Type" => "application/json" }
        )
      end

      def perform(file_path, **options)
        images.translate_text(file_path: file_path, target: "it", include_layout: true, **options)
      end

      it_behaves_like "an image endpoint with reasoning",
                      "/v2/images/translate-text", "include_layout", "true"
    end
  end
end
