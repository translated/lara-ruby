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
      attr_reader :id, :source, :source_language, :target_language, :status, :models, :explanation

      def initialize(result)
        super()
        @id = result.fetch("id")
        @source = result.fetch("source")
        @source_language = result.fetch("source_language")
        @target_language = result.fetch("target_language")
        @status = result.fetch("status")
        @models = result["models"]
        @explanation = result["explanation"]
      end
    end

    # Per-model verdict rates range from 0 to 1 and are nil when no sources complete.
    class EvaluateSummary < Base
      attr_reader :total_sources, :completed_sources, :models

      def initialize(summary)
        super()
        @total_sources = summary.fetch("total_sources")
        @completed_sources = summary.fetch("completed_sources")
        @models = summary.fetch("models").transform_values do |rates|
          rates.slice("pass_rate", "fail_rate", "unknown_rate")
        end
      end
    end
  end
end
