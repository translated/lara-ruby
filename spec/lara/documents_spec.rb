# frozen_string_literal: true

require "tempfile"
require "spec_helper"

RSpec.describe Lara::Documents do
  let(:base_url) { Lara::Client::DEFAULT_BASE_URL }
  let(:credentials) { Lara::Credentials.new("test-id", "test-secret") }
  let(:client) { Lara::Client.new(credentials, base_url: base_url) }
  let(:s3_double) do
    double("S3Client").tap do |s3|
      allow(s3).to receive(:upload).and_return(nil)
      allow(s3).to receive(:download).and_return("translated file bytes")
    end
  end
  let(:documents) { described_class.new(client, s3_double) }

  let(:document_id) { "doc_2Cd3Ef4Gh5Ij6Kl7Mn8Op" }

  def doc_content
    api_content_fixture("document")
  end

  describe "#upload" do
    it "fetches upload-url, uploads to S3, posts document and returns Document" do
      upload_url_response = { "url" => "https://s3-fake.example.com/upload", "fields" => { "key" => "s3key-1" } }
      stub_request(:get, "#{base_url}/v2/documents/upload-url")
        .with(query: hash_including({}))
        .to_return(
          status: 200,
          body: upload_url_response.to_json,
          headers: { "Content-Type" => "application/json" }
        )
      stub_request(:post, "#{base_url}/v2/documents").to_return(
        status: 200,
        body: doc_content.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      Tempfile.create(["doc", ".docx"]) do |f|
        f.write("content")
        f.rewind
        doc = documents.upload(file_path: f.path, filename: "test.docx", target: "it", source: "en")
        expect(doc).to be_a(Lara::Models::Document)
        expect(doc.id).to eq(document_id)
        expect(doc.status).to eq("translated")
        expect(s3_double).to have_received(:upload).with(url: upload_url_response["url"],
                                                         fields: upload_url_response["fields"], io: f.path)
      end
    end

    it "sends X-No-Trace when no_trace true" do
      upload_url_response = { "url" => "https://s3-fake.example.com/upload", "fields" => { "key" => "k1" } }
      stub_request(:get, "#{base_url}/v2/documents/upload-url")
        .with(query: hash_including({}))
        .to_return(
          status: 200,
          body: upload_url_response.to_json,
          headers: { "Content-Type" => "application/json" }
        )
      stub_request(:post, "#{base_url}/v2/documents").to_return(
        status: 200,
        body: doc_content.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      Tempfile.create(["doc", ".docx"]) do |f|
        f.rewind
        documents.upload(file_path: f.path, filename: "x.docx", target: "it", no_trace: true)
        expect(WebMock).to have_requested(:post,
                                          "#{base_url}/v2/documents").with(headers: { "X-No-Trace" => "true" })
      end
    end
  end

  describe "#status" do
    it "returns Document" do
      stub_request(:get, "#{base_url}/v2/documents/#{document_id}").to_return(
        status: 200,
        body: doc_content.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      doc = documents.status(document_id)
      expect(doc).to be_a(Lara::Models::Document)
      expect(doc.id).to eq(document_id)
      expect(doc.status).to eq("translated")
    end
  end

  describe "#get_styleguide_report" do
    let(:path) { "#{base_url}/v2/documents/#{document_id}/styleguide-report" }

    it "returns an empty report by default" do
      stub_request(:get, path).to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: "{}")
      expect(documents.get_styleguide_report(document_id)).to eq({})
    end

    it "decodes blocks, changes, grouped matches and warnings in a verbose report" do
      block = { text: "Salve" }
      segment = {
        content_type: "text/plain", source_language: "en", translation: [block],
        styleguide_results: {
          original_translation: [{ text: "Ciao" }],
          changes: [{ original_translation: "Ciao", refined_translation: "Salve", explanation: "Formal greeting" }]
        },
        adapted_to_matches: [[{ memory: "mem_1", language: %w[en it], sentence: "Hello", translation: "Ciao", score: 0.9 }]],
        glossaries_matches: [[]]
      }
      warning = {
        prosa: { applied: false, error: { status_code: 503, message: "Unavailable" } },
        layout: { message: "Formatting adjusted" }
      }
      skipped = { content_type: "text/plain", source_language: "en", translation: [block], warnings: warning }

      stub_request(:get, path).with(query: { "verbose" => "true" })
                              .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                                         body: { "2" => segment, "7" => skipped }.to_json)
      report = documents.get_styleguide_report(document_id, verbose: true)
      expect(report.keys).to contain_exactly(2, 7)
      expect(report[2].translation.first.text).to eq("Salve")
      expect(report[2].styleguide_results.original_translation.first.text).to eq("Ciao")
      expect(report[2].styleguide_results.changes.first.explanation).to eq("Formal greeting")
      expect(report[2].adapted_to_matches.first.first.score).to eq(0.9)
      expect(report[2].glossaries_matches).to eq([[]])
      expect(report[7].styleguide_results).to be_nil
      expect(report[7].warnings.prosa.error.status_code).to eq(503)
    end
  end

  describe "#download" do
    it "fetches download-url and returns S3 download body" do
      download_url = "https://s3-fake.example.com/download/#{document_id}"
      stub_request(:get, "#{base_url}/v2/documents/#{document_id}/download-url").to_return(
        status: 200,
        body: { "url" => download_url }.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      result = documents.download(document_id)
      expect(result).to eq("translated file bytes")
      expect(s3_double).to have_received(:download).with(url: download_url)
    end
  end

  describe "#translate" do
    it "uploads, polls until translated, downloads and returns bytes" do
      upload_url_response = { "url" => "https://s3-fake.example.com/upload", "fields" => { "key" => "k1" } }
      download_url = "https://s3-fake.example.com/download/#{document_id}"
      stub_request(:get, "#{base_url}/v2/documents/upload-url")
        .with(query: hash_including({}))
        .to_return(
          status: 200,
          body: upload_url_response.to_json,
          headers: { "Content-Type" => "application/json" }
        )
      stub_request(:post, "#{base_url}/v2/documents").to_return(
        status: 200,
        body: doc_content.merge("status" => "translated").to_json,
        headers: { "Content-Type" => "application/json" }
      )
      stub_request(:get, "#{base_url}/v2/documents/#{document_id}").to_return(
        status: 200,
        body: doc_content.merge("status" => "translated").to_json,
        headers: { "Content-Type" => "application/json" }
      )
      stub_request(:get, "#{base_url}/v2/documents/#{document_id}/download-url").to_return(
        status: 200,
        body: { "url" => download_url }.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      documents.instance_variable_set(:@polling_interval, 0)
      Tempfile.create(["doc", ".docx"]) do |f|
        f.rewind
        result = documents.translate(file_path: f.path, filename: "test.docx", target: "it",
                                     styleguide_id: "stg_1", styleguide_explanation_language: "en")
        expect(WebMock).to have_requested(:post, "#{base_url}/v2/documents").with(
          body: hash_including("styleguide_id" => "stg_1", "styleguide_explanation_language" => "en")
        )
        expect(result).to eq("translated file bytes")
      end
    end

    it "raises LaraApiError when status becomes error" do
      upload_url_response = { "url" => "https://s3-fake.example.com/upload", "fields" => { "key" => "k1" } }
      stub_request(:get, "#{base_url}/v2/documents/upload-url")
        .with(query: hash_including({}))
        .to_return(
          status: 200,
          body: upload_url_response.to_json,
          headers: { "Content-Type" => "application/json" }
        )
      stub_request(:post, "#{base_url}/v2/documents").to_return(
        status: 200,
        body: doc_content.merge("id" => document_id, "status" => "initialized").to_json,
        headers: { "Content-Type" => "application/json" }
      )
      stub_request(:get, "#{base_url}/v2/documents/#{document_id}").to_return(
        status: 200,
        body: doc_content.merge("id" => document_id, "status" => "error",
                                "error_reason" => "Conversion failed").to_json,
        headers: { "Content-Type" => "application/json" }
      )
      documents.instance_variable_set(:@polling_interval, 0)
      Tempfile.create(["doc", ".docx"]) do |f|
        f.rewind
        expect { documents.translate(file_path: f.path, filename: "test.docx", target: "it") }
          .to raise_error(Lara::LaraApiError, /Conversion failed/)
      end
    end
  end
end
