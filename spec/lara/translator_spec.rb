# frozen_string_literal: true

require "spec_helper"

RSpec.describe Lara::Translator do
  let(:base_url) { Lara::Client::DEFAULT_BASE_URL }
  let(:translator) do
    described_class.new(access_key_id: "test-id", access_key_secret: "test-secret",
                        base_url: base_url)
  end

  def stub_translate(body)
    stub_request(:post, "#{base_url}/v2/translate").to_return(
      status: 200,
      body: body.to_json,
      headers: { "Content-Type" => "application/json" }
    )
  end

  def stub_languages(content)
    stub_request(:get, "#{base_url}/v2/languages").to_return(
      status: 200,
      body: content.to_json,
      headers: { "Content-Type" => "application/json" }
    )
  end

  describe "#initialize" do
    it "accepts credentials object" do
      creds = Lara::Credentials.new("id", "secret")
      t = described_class.new(credentials: creds)
      expect(t.client).to be_a(Lara::Client)
      expect(t.memories).to be_a(Lara::Memories)
      expect(t.glossaries).to be_a(Lara::Glossaries)
      expect(t.documents).to be_a(Lara::Documents)
    end

    it "accepts access_key_id and access_key_secret" do
      t = described_class.new(access_key_id: "id", access_key_secret: "secret")
      expect(t.client).to be_a(Lara::Client)
    end

    it "raises ArgumentError when neither credentials nor keys provided" do
      expect do
        described_class.new(access_key_id: "id")
      end.to raise_error(ArgumentError,
                         /must be provided/)
      expect do
        described_class.new(access_key_secret: "secret")
      end.to raise_error(ArgumentError,
                         /must be provided/)
      expect { described_class.new }.to raise_error(ArgumentError, /must be provided/)
    end
  end

  describe "#translate" do
    [{}, { strict_languages: nil }, { strict_languages: true }, { strict_languages: false }].each do |options|
      it "serializes strict_languages for #{options.inspect}" do
        stub_translate("translation" => "Ciao", "source_language" => "en",
                       "content_type" => "text/plain")
        translator.translate("Hello", target: "it", **options)
        expect(WebMock).to(have_requested(:post, "#{base_url}/v2/translate").with do |request|
          body = JSON.parse(request.body)
          if options[:strict_languages].nil?
            !body.key?("strict_languages")
          else
            body.fetch("strict_languages") == options[:strict_languages]
          end
        end)
      end
    end

    [{}, { multiline: nil }].each do |options|
      it "omits multiline for #{options.inspect}" do
        stub_translate("translation" => "Ciao", "source_language" => "en",
                       "content_type" => "text/plain")
        translator.translate("Hello", target: "it", **options)
        expect(WebMock).to(have_requested(:post, "#{base_url}/v2/translate").with do |request|
          !JSON.parse(request.body).key?("multiline")
        end)
      end
    end

    [true, false].each do |multiline|
      it "sends explicit multiline=#{multiline}" do
        stub_translate("translation" => "Ciao", "source_language" => "en",
                       "content_type" => "text/plain")
        translator.translate("Hello", target: "it", multiline: multiline)
        expect(WebMock).to(have_requested(:post, "#{base_url}/v2/translate").with do |request|
          JSON.parse(request.body).fetch("multiline") == multiline
        end)
      end
    end

    %w[low medium high].each do |effort|
      it "sends #{effort} reasoning effort" do
        stub_translate("translation" => "Ciao", "source_language" => "en-US", "content_type" => "text/plain")
        translator.translate("Hello", target: "it-IT", reasoning: true, reasoning_effort: effort)
        expect(WebMock).to(have_requested(:post, "#{base_url}/v2/translate").with do |request|
          body = JSON.parse(request.body)
          body["effort"] == effort && body["reasoning"] == true
        end)
      end
    end

    [false, true].each do |reasoning|
      it "omits unset reasoning_effort with reasoning=#{reasoning}" do
        stub_translate("translation" => "Ciao", "source_language" => "en-US", "content_type" => "text/plain")
        translator.translate("Hello", target: "it-IT", reasoning: reasoning)
        expect(WebMock).to(have_requested(:post, "#{base_url}/v2/translate").with do |request|
          !JSON.parse(request.body).key?("effort")
        end)
      end
    end

    [{ url: "https://example.com/storefront.png" },
     [{ url: "data:image/png;base64,aW1hZ2U=" }], []].each do |context|
      it "sends image context #{context.inspect} unchanged" do
        stub_translate("translation" => "Aperto", "source_language" => "en-US", "content_type" => "text/plain")
        translator.translate("Open", target: "it-IT", reasoning: true, image_context: context)
        expect(WebMock).to(have_requested(:post, "#{base_url}/v2/translate").with do |request|
          body = JSON.parse(request.body)
          body["image_context"] == JSON.parse(context.to_json) && body["reasoning"] == true
        end)
      end
    end

    it "omits image context for text-only translation" do
      stub_translate("translation" => "Aperto", "source_language" => "en-US", "content_type" => "text/plain")
      translator.translate("Open", target: "it-IT")
      expect(WebMock).to(have_requested(:post, "#{base_url}/v2/translate").with do |request|
        !JSON.parse(request.body).key?("image_context")
      end)
    end

    it "exposes image recovery warnings in callbacks and the final result" do
      response = {
        "content_type" => "text/plain", "source_language" => "en-US", "translation" => "Aperto",
        "warnings" => { "reasoning" => { "applied" => true, "warnings" => [
          { "code" => "image_context_unavailable", "message" => "Image unavailable" }
        ] } }
      }
      allow(translator.client).to receive(:post).and_yield(response).and_return(response)
      partials = []
      result = translator.translate("Open", target: "it-IT", reasoning: true,
                                            image_context: { url: "https://example.com/storefront.png" }) do |partial|
        partials << partial
      end
      [partials.fetch(0), result].each do |value|
        expect(value.warnings.reasoning.applied).to be(true)
        expect(value.warnings.reasoning.error).to be_nil
        expect(value.warnings.reasoning.warnings.first.code).to eq("image_context_unavailable")
      end
    end

    it "translates string and returns TextResult" do
      stub_translate("translation" => "Ciao", "source_language" => "en",
                     "content_type" => "text/plain")
      result = translator.translate("Hello", target: "it")
      expect(result).to be_a(Lara::Models::TextResult)
      expect(result.translation).to eq("Ciao")
      expect(result.source_language).to eq("en")
    end

    it "translates array of strings" do
      stub_translate("translation" => %w[Ciao mondo], "source_language" => "en",
                     "content_type" => "text/plain")
      result = translator.translate(%w[Hello world], target: "it")
      expect(result.translation).to eq(%w[Ciao mondo])
    end

    it "translates array of TextBlock" do
      stub_translate("translation" => %w[Ciao mondo], "source_language" => "en",
                     "content_type" => "text/plain")
      blocks = [Lara::Models::TextBlock.new(text: "Hello", translatable: true),
                Lara::Models::TextBlock.new(text: "world", translatable: false)]
      result = translator.translate(blocks, target: "it")
      expect(result.translation).to eq(%w[Ciao mondo])
    end

    it "sends no_trace header when no_trace true" do
      stub_translate("translation" => "x", "source_language" => "en",
                     "content_type" => "text/plain")
      translator.translate("x", target: "it", no_trace: true)
      expect(WebMock).to have_requested(:post,
                                        "#{base_url}/v2/translate").with(headers: { "X-No-Trace" => "true" })
    end

    it "maps use_cache true to yes and false to no" do
      stub_translate("translation" => "x", "source_language" => "en",
                     "content_type" => "text/plain")
      translator.translate("x", target: "it", use_cache: true)
      expect(WebMock).to(have_requested(:post, "#{base_url}/v2/translate").with do |req|
        body = JSON.parse(req.body)
        body["use_cache"] == "yes"
      end)
    end

    it "raises ArgumentError for non-string non-array text" do
      expect do
        translator.translate(123, target: "it")
      end.to raise_error(ArgumentError, /string or an iterable/)
    end

    it "raises ArgumentError for mixed array" do
      expect do
        translator.translate(["a", 1], target: "it")
      end.to raise_error(ArgumentError, /TextBlock objects/)
    end
  end

  describe "#detect" do
    it "returns DetectResult with language and predictions" do
      stub_request(:post, "#{base_url}/v2/detect/language").to_return(
        status: 200,
        body: {
          "language" => "en",
          "content_type" => "text/plain",
          "predictions" => [
            { "language" => "en", "confidence" => 0.95 },
            { "language" => "de", "confidence" => 0.03 }
          ]
        }.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      result = translator.detect("Hello world")
      expect(result).to be_a(Lara::Models::DetectResult)
      expect(result.language).to eq("en")
      expect(result.content_type).to eq("text/plain")
      expect(result.predictions.size).to eq(2)
      expect(result.predictions.first.language).to eq("en")
      expect(result.predictions.first.confidence).to eq(0.95)
    end

    it "sends hint and passlist when provided" do
      stub_request(:post, "#{base_url}/v2/detect/language").to_return(
        status: 200,
        body: {
          "language" => "it",
          "content_type" => "text/plain",
          "predictions" => []
        }.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      translator.detect("Ciao", hint: "it", passlist: %w[it en])
      expect(WebMock).to(have_requested(:post, "#{base_url}/v2/detect/language").with do |req|
        body = JSON.parse(req.body)
        body["hint"] == "it" && body["passlist"] == %w[it en]
      end)
    end
  end

  describe "#get_languages" do
    it "returns list of supported language codes" do
      stub_languages(%w[en-US it-IT fr-FR])
      result = translator.get_languages
      expect(result).to eq(%w[en-US it-IT fr-FR])
    end
  end

  describe "attr_readers" do
    it "exposes client, memories, glossaries, documents" do
      t = described_class.new(access_key_id: "a", access_key_secret: "b")
      expect(t.client).to be_a(Lara::Client)
      expect(t.memories).to be_a(Lara::Memories)
      expect(t.glossaries).to be_a(Lara::Glossaries)
      expect(t.documents).to be_a(Lara::Documents)
    end

    it "exposes images and audio" do
      t = described_class.new(access_key_id: "a", access_key_secret: "b")
      expect(t.images).to be_a(Lara::Images)
      expect(t.audio).to be_a(Lara::AudioTranslator)
    end
  end

  describe "#initialize with auth_token" do
    it "accepts auth_token directly" do
      token = Lara::AuthToken.new("jwt", "refresh")
      t = described_class.new(auth_token: token)
      expect(t.client).to be_a(Lara::Client)
    end
  end
end
