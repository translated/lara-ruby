# frozen_string_literal: true

require_relative "base"

module Lara
  module Models
    class TextBlock < Base
      attr_reader :text, :translatable

      def initialize(text:, translatable: true)
        super()
        @text = text
        @translatable = !!translatable
      end
    end

    class NGMemoryMatch < Base
      attr_reader :memory, :tuid, :language, :sentence, :translation, :score

      def initialize(memory:, language:, sentence:, translation:, tuid: nil, score: nil)
        super()
        @memory = memory
        @score = score
        @tuid = tuid
        @language = language
        @sentence = sentence
        @translation = translation
      end
    end

    class NGGlossaryMatch < Base
      attr_reader :glossary, :language, :term, :translation

      def initialize(glossary:, language:, term:, translation:)
        super()
        @glossary = glossary
        @language = language
        @term = term
        @translation = translation
      end
    end

    class DetectedProfanity < Base
      attr_reader :text, :start_char_index, :end_char_index, :score

      def initialize(text:, start_char_index:, end_char_index:, score:)
        super()
        @text = text
        @start_char_index = start_char_index
        @end_char_index = end_char_index
        @score = score
      end
    end

    class ProfanityDetectResult < Base
      attr_reader :masked_text, :profanities, :error

      def initialize(masked_text:, profanities: [], error: nil)
        super()
        @masked_text = masked_text
        @profanities = profanities.map do |p|
          DetectedProfanity.new(
            text: p["text"] || p[:text],
            start_char_index: p["start_char_index"] || p[:start_char_index],
            end_char_index: p["end_char_index"] || p[:end_char_index],
            score: p["score"] || p[:score]
          )
        end
        @error = error
      end
    end

    # Wraps profanity detection results for both target and (optionally) source text.
    # Returned in TextResult#profanities when profanities_detect is set.
    class ProfanitiesResult < Base
      # @return [ProfanityDetectResult, Array<ProfanityDetectResult, nil>, nil]
      attr_reader :target
      # @return [ProfanityDetectResult, Array<ProfanityDetectResult, nil>, nil]
      attr_reader :source

      def initialize(target: nil, source: nil)
        super()
        @target = target
        @source = source
      end
    end

    class StyleguideChange < Base
      attr_reader :id, :original_translation, :refined_translation, :explanation

      def initialize(id:, original_translation:, refined_translation:, explanation:)
        super()
        @id = id
        @original_translation = original_translation
        @refined_translation = refined_translation
        @explanation = explanation
      end

      def to_s
        "StyleguideChange{id='#{id}', explanation='#{explanation}'}"
      end
    end

    class StyleguideResults < Base
      attr_reader :original_translation, :changes

      def initialize(original_translation:, changes: [])
        super()
        @original_translation = original_translation
        @changes = changes
      end

      def to_s
        "StyleguideResults{changes=#{changes&.size || 0}}"
      end
    end

    class Styleguide < Base
      attr_reader :id, :name, :content, :owner_id, :created_at, :updated_at, :shared_at, :permission_mask

      def initialize(id:, name:, content: nil, owner_id: nil, created_at: nil, updated_at: nil,
                     shared_at: nil, permission_mask: nil, **_kwargs)
        super()
        @id = id
        @name = name
        @content = content
        @owner_id = owner_id
        @created_at = Base.parse_time(created_at)
        @updated_at = Base.parse_time(updated_at)
        @shared_at = Base.parse_time(shared_at)
        # Effective combined mask in GET list/detail; selected share's stored mask in GET /shares.
        # Nil when omitted, including non-GET responses.
        @permission_mask = permission_mask
      end

      def to_s
        "Styleguide{id='#{id}', name='#{name}'}"
      end
    end

    class DetectPrediction < Base
      attr_reader :language, :confidence

      def initialize(language:, confidence:)
        super()
        @language = language
        @confidence = confidence
      end
    end

    class DetectResult < Base
      attr_reader :language, :content_type, :predictions

      def initialize(language:, content_type:, predictions: [])
        super()
        @language = language
        @content_type = content_type
        @predictions = predictions.map { |p| DetectPrediction.new(**p.transform_keys(&:to_sym)) }
      end
    end

    class QualityEstimationResult < Base
      attr_reader :score

      def initialize(score:)
        super()
        @score = score
      end
    end

    class IntelligenceError < Base
      attr_reader :status_code, :message

      def initialize(status_code:, message:)
        super()
        @status_code = status_code
        @message = message
      end

      def self.from_hash(hash)
        return nil if hash.nil?

        new(status_code: hash["statusCode"] || hash["status_code"], message: hash["message"])
      end
    end

    class IntelligenceFailure < Base
      attr_reader :applied, :error

      def initialize(applied:, error:)
        super()
        @applied = applied
        @error = IntelligenceError.from_hash(error)
      end
    end

    # Applied is false or "partial" for reference retrieval failures.
    class ReferenceRetrievalFailure < IntelligenceFailure
    end

    class ReasoningWarning < Base
      attr_reader :code, :message

      def initialize(code:, message:)
        super()
        @code = code
        @message = message
      end
    end

    class ReasoningFeedback < Base
      attr_reader :applied, :error, :warnings

      def initialize(applied:, error: nil, warnings: [])
        super()
        @applied = applied
        @error = IntelligenceError.from_hash(error)
        @warnings = warnings.map { |warning| ReasoningWarning.new(**warning.transform_keys(&:to_sym)) }
      end
    end

    class TextWarnings < Base
      attr_reader :reasoning, :references, :prosa

      def self.from_hash(hash)
        return nil if hash.nil?

        new(**hash.transform_keys(&:to_sym).slice(:reasoning, :references, :prosa))
      end

      def initialize(reasoning: nil, references: nil, prosa: nil)
        super()
        @reasoning = ReasoningFeedback.new(**reasoning.transform_keys(&:to_sym)) if reasoning
        @references = ReferenceRetrievalFailure.new(**references.transform_keys(&:to_sym)) if references
        @prosa = IntelligenceFailure.new(**prosa.transform_keys(&:to_sym)) if prosa
      end
    end

    class TextResult < Base
      attr_reader :content_type, :source_language, :translation,
                  :adapted_to, :glossaries,
                  :adapted_to_matches, :glossaries_matches,
                  :profanities, :styleguide_results, :warnings

      def self.from_hash(hash)
        return nil unless hash.is_a?(Hash)

        translation = hash["translation"]
        if translation.is_a?(Array) && !translation.all?(String)
          translation = translation.map do |e|
            TextBlock.new(text: e["text"],
                          translatable: e.fetch("translatable", true))
          end
        end

        adapted_to_matches = convert_matches(hash["adapted_to_matches"], NGMemoryMatch)
        glossaries_matches = convert_matches(hash["glossaries_matches"], NGGlossaryMatch)
        profanities = convert_profanities(hash["profanities"])
        styleguide_results = convert_styleguide_results(hash["styleguide_results"])

        new(
          content_type: hash["content_type"],
          source_language: hash["source_language"],
          translation: translation,
          adapted_to: hash["adapted_to"],
          glossaries: hash["glossaries"],
          adapted_to_matches: adapted_to_matches,
          glossaries_matches: glossaries_matches,
          profanities: profanities,
          styleguide_results: styleguide_results,
          warnings: TextWarnings.from_hash(hash["warnings"])
        )
      end

      def initialize(content_type:, source_language:, translation:, adapted_to: nil, glossaries: nil,
                     adapted_to_matches: nil, glossaries_matches: nil, profanities: nil,
                     styleguide_results: nil, warnings: nil)
        super()
        @content_type = content_type
        @source_language = source_language
        @translation = translation
        @adapted_to = adapted_to
        @glossaries = glossaries
        @adapted_to_matches = adapted_to_matches
        @glossaries_matches = glossaries_matches
        @profanities = profanities
        @styleguide_results = styleguide_results
        @warnings = warnings
      end

      class << self
        private

        def convert_matches(value, klass)
          return nil if value.nil?

          return unless value.is_a?(Array)

          if value.empty?
            []
          elsif value.first.is_a?(Array)
            value.map { |arr| arr.map { |h| build_match(klass, h) } }
          else
            value.map { |h| build_match(klass, h) }
          end
        end

        def convert_profanities(value)
          return nil if value.nil?
          return nil unless value.is_a?(Hash)
          return nil unless value.key?("target") || value.key?("source")

          ProfanitiesResult.new(
            target: parse_profanity_value(value["target"]),
            source: parse_profanity_value(value["source"])
          )
        end

        def parse_profanity_value(value)
          return nil if value.nil?

          if value.is_a?(Hash)
            ProfanityDetectResult.new(
              masked_text: value["masked_text"],
              profanities: value["profanities"] || [],
              error: value["error"]
            )
          elsif value.is_a?(Array)
            value.map do |v|
              next nil if v.nil?

              ProfanityDetectResult.new(
                masked_text: v["masked_text"],
                profanities: v["profanities"] || [],
                error: v["error"]
              )
            end
          end
        end

        def convert_styleguide_results(value)
          return nil if value.nil?
          return nil unless value.is_a?(Hash)

          original_translation = value["original_translation"]
          changes = (value["changes"] || []).map do |c|
            StyleguideChange.new(
              id: c["id"],
              original_translation: c["original_translation"],
              refined_translation: c["refined_translation"],
              explanation: c["explanation"]
            )
          end

          StyleguideResults.new(
            original_translation: original_translation,
            changes: changes
          )
        end

        def build_match(klass, h)
          case klass.name.split("::").last
          when "NGMemoryMatch"
            NGMemoryMatch.new(
              memory: h["memory"],
              score: h["score"],
              tuid: h["tuid"],
              language: h["language"],
              sentence: h["sentence"],
              translation: h["translation"]
            )
          when "NGGlossaryMatch"
            NGGlossaryMatch.new(
              glossary: h["glossary"],
              language: h["language"],
              term: h["term"],
              translation: h["translation"]
            )
          end
        end
      end
    end
  end
end
