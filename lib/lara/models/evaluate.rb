# frozen_string_literal: true

require_relative "base"

module Lara
  module Models
    class EvaluateResponse < Base
      attr_reader :results, :summary

      def initialize(response)
        super()
        @results = response.fetch("results").map { |result| EvaluateResult.new(result) }
        @summary = EvaluateSummary.new(response["summary"]) if response["summary"]
      end
    end

    class EvaluateResult < Base
      attr_reader :id, :source, :source_language, :target_language, :status, :translations, :explanation

      def initialize(result)
        super()
        @id = result.fetch("id")
        @source = result.fetch("source")
        @source_language = result.fetch("source_language")
        @target_language = result.fetch("target_language")
        @status = result.fetch("status")
        @translations = result["translations"]
        @explanation = result["explanation"]
      end
    end

    # Per-model verdict rates range from 0 to 1 and are nil when no sources complete.
    class EvaluateSummary < Base
      attr_reader :winner, :winner_confidence, :total_sources, :completed_sources, :translations

      def initialize(summary)
        super()
        @winner = summary["winner"]
        @winner_confidence = summary["winner_confidence"]
        @total_sources = summary.fetch("total_sources")
        @completed_sources = summary.fetch("completed_sources")
        @translations = summary.fetch("translations").transform_values do |rates|
          rates.slice("pass_rate", "fail_rate", "unknown_rate", "margin_of_error", "confidence_interval")
        end
      end
    end
  end
end
