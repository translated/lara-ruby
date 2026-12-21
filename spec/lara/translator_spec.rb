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

  describe "#evaluate" do
    let(:url) { "#{base_url}/v2/evaluate" }
    let(:translations) { { "my_model" => { translation: "Ciao" }, "myModel" => { translation: "Salve" } } }
    let(:source_fields) { { source: "Hello", source_language: "en", target_language: "it" } }
    let(:source) { source_fields.merge(translations: translations) }
    let(:failed) { { id: "1", source: "Hello", source_language: "en", target_language: "it", status: "fail" } }

    let(:all_failed_summary) do
      rates = { pass_rate: nil, fail_rate: nil, unknown_rate: nil, margin_of_error: nil, confidence_interval: nil }
      { winner: nil, winner_confidence: nil, total_sources: 1, completed_sources: 0,
        translations: translations.transform_values { rates } }
    end

    it "sends a single object and preserves model names and verdicts" do
      result = failed.merge(status: "completed", explanation: "Both fit.",
                            translations: translations.transform_values { |value| value.merge(verdict: "PASS") })
      stub_request(:post, url).with(body: source.to_json).to_return(
        body: { results: [result] }.to_json, headers: { "Content-Type" => "application/json" }
      )
      response = translator.evaluate(source_fields.merge(models: translations, context_description: nil))
      expect(response.summary).to be_nil
      expect(response.results.first.translations.keys).to contain_exactly("my_model", "myModel")
      expect(response.results.first.translations["myModel"]["verdict"]).to eq("PASS")
    end

    it "resubmits completed candidates with only their translation text in single and batch requests" do
      completed = failed.merge(status: "completed", explanation: "Both fit.",
                               translations: translations.transform_values { |candidate| candidate.merge(verdict: "PASS") })
      stub_request(:post, url).with(body: source.to_json).to_return(body: { results: [completed] }.to_json)
      stub_request(:post, url).with(body: [source].to_json).to_return(
        body: { results: [failed], summary: all_failed_summary }.to_json
      )

      returned_translations = translator.evaluate(source).results.first.translations
      translator.evaluate(source.transform_keys(&:to_s).merge("translations" => returned_translations))
      symbol_keyed_candidates = returned_translations.transform_values { |candidate| candidate.transform_keys(&:to_sym) }
      translator.evaluate([source_fields.merge(models: symbol_keyed_candidates)])

      expect(WebMock).to have_requested(:post, url).with(body: source.to_json).twice
      expect(WebMock).to have_requested(:post, url).with(body: [source].to_json).once
      expect(returned_translations.fetch("my_model").fetch("verdict")).to eq("PASS")
    end

    %w[low medium high].each do |effort|
      it "sends #{effort} effort in the query for a single source given as keyword fields" do
        stub_request(:post, url).with(query: { reasoning_effort: effort }, body: source.to_json).to_return(
          body: { results: [failed] }.to_json, headers: { "Content-Type" => "application/json" }
        )
        expect(translator.evaluate(**source, reasoning_effort: effort).results.size).to eq(1)
      end
    end

    it "sends medium effort once and reads a partially completed batch" do
      batch = [source, source]
      completed = failed.merge(id: "2", status: "completed", explanation: "The judges disagreed on Salve.",
                               translations: { "my_model" => translations.fetch("my_model").merge(verdict: "PASS"),
                                               "myModel" => translations.fetch("myModel").merge(verdict: "UNKNOWN") })
      rates = {
        "my_model" => { "pass_rate" => 1, "fail_rate" => 0, "unknown_rate" => 0,
                        "margin_of_error" => 0, "confidence_interval" => { "lower" => 1, "upper" => 1 } },
        "myModel" => { "pass_rate" => 0, "fail_rate" => 0, "unknown_rate" => 1,
                       "margin_of_error" => 0, "confidence_interval" => { "lower" => 0, "upper" => 0 } }
      }
      summary = { winner: "my_model", winner_confidence: nil, total_sources: 2, completed_sources: 1, translations: rates }
      stub_request(:post, url).with(query: { reasoning_effort: "medium" }, body: batch.to_json).to_return(
        body: { results: [failed, completed], summary: summary }.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      response = translator.evaluate([source_fields.merge("models" => translations), source], reasoning_effort: "medium")
      expect(response.results.map(&:id)).to eq(%w[1 2])
      expect(response.results.last.translations.fetch("myModel").fetch("verdict")).to eq("UNKNOWN")
      expect(response.summary.total_sources).to eq(2)
      expect(response.summary.completed_sources).to eq(1)
      expect(response.summary.winner).to eq("my_model")
      expect(response.summary.winner_confidence).to be_nil
      expect(response.summary.translations).to eq(rates)
    end

    it "sends a one-element array and reads null rates for every model when all sources fail" do
      batch = [source.merge(adapt_to: [], context_description: ["Greeting"])]
      stub_request(:post, url).with(body: batch.to_json).to_return(
        body: { results: [failed], summary: all_failed_summary }.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      response = translator.evaluate(batch)
      expect(response.results.map(&:id)).to eq(["1"])
      expect(response.results.first.translations).to be_nil
      expect(response.summary.total_sources).to eq(1)
      expect(response.summary.winner).to be_nil
      expect(response.summary.winner_confidence).to be_nil
      expect(response.summary.completed_sources).to eq(0)
      expect(response.summary.translations.keys).to contain_exactly("my_model", "myModel")
      expect(response.summary.translations.values).to all(eq("pass_rate" => nil, "fail_rate" => nil,
                                                       "unknown_rate" => nil, "margin_of_error" => nil, "confidence_interval" => nil))
    end

    [{}, { connection_timeout: 3 }, { read_timeout: 15 },
     { connection_timeout: 7, read_timeout: 3600 }].each do |options|
      it "applies independent timeouts for evaluations and ordinary requests with #{options}" do
        defaults = Net::HTTP.new("localhost")
        open_timeout = options.fetch(:connection_timeout, defaults.open_timeout)
        transport = nil
        allow(Net::HTTP).to receive(:new).and_wrap_original do |new_http, *args|
          transport = new_http.call(*args)
        end
        sdk = described_class.new(credentials: test_credentials, base_url: base_url, **options)
        stub_request(:post, url).with(body: source.to_json).to_return(body: { results: [failed] }.to_json)
        stub_request(:post, url).with(body: [source].to_json).to_return(
          body: { results: [failed], summary: all_failed_summary }.to_json
        )
        stub_languages(%w[en it])

        [[source, 2700], [[source], nil]].each do |input, default_timeout|
          sdk.evaluate(input)
          expect(transport.open_timeout).to eq(open_timeout)
          expect(transport.read_timeout).to eq(options.fetch(:read_timeout, default_timeout))
        end

        sdk.get_languages
        expect(transport.open_timeout).to eq(open_timeout)
        expect(transport.read_timeout).to eq(options.fetch(:read_timeout, defaults.read_timeout))
      end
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

    it "exposes images, audio and video" do
      t = described_class.new(access_key_id: "a", access_key_secret: "b")
      expect(t.images).to be_a(Lara::Images)
      expect(t.audio).to be_a(Lara::AudioTranslator)
      expect(t.video).to be_a(Lara::VideoTranslator)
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
