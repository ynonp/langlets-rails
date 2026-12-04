class PhraseTokenUser < ApplicationRecord
  CUSTOM_SOURCE = "Added by you".freeze
  LEADING_JUNK = /\A[^\p{L}\p{N}]+/u
  TRAILING_JUNK = /[^\p{L}\p{N}]+\z/u

  class InputError < StandardError
    attr_reader :code

    def initialize(code)
      @code = code
      super(code.to_s)
    end
  end

  class InvalidInput < StandardError; end

  belongs_to :user
  belongs_to :phrase_token
  belongs_to :language
  belongs_to :last_review_lesson, class_name: "Lesson", optional: true
  has_one_attached :illustration
  before_validation :pin_available_language, on: :create
  after_commit :refresh_review_lesson, on: [ :create, :update, :destroy ],
    if: -> { destroyed? || previously_new_record? || saved_changes.except("updated_at").present? }

  validates :phrase_token_id, uniqueness: { scope: :user_id }

  attr_writer :resolved_source

  # "Stop practising" keeps the word in the vocabulary list but takes it out of
  # every review lesson. Anything that builds or offers a review filters on
  # `practising`; anything that lists vocabulary does not.
  scope :practising, -> { where(practicing: true) }
  scope :paused, -> { where(practicing: false) }
  scope :due, -> { practising.where("next_review_at IS NULL OR next_review_at <= ?", Time.zone.now) }
  scope :missing_review_illustration, -> {
    dictionary_images = DictionaryLookup.with_ready_illustration.where(<<~SQL.squish)
      dictionary_lookups.user_id = phrase_token_users.user_id
      AND dictionary_lookups.phrase_token_id = phrase_token_users.phrase_token_id
      AND dictionary_lookups.native_language_id = phrase_token_users.language_id
    SQL

    joins(phrase_token: :phrase)
      .where(phrases: { medium_id: nil })
      .where("phrases.user_id = phrase_token_users.user_id")
      .where.missing(:illustration_attachment)
      .where.not(dictionary_images.arel.exists)
  }

  REVIEW_INTERVALS = [ 0.days, 1.day, 3.days, 7.days, 14.days, 30.days ].freeze
  enum :familiarity, { new_word: 0, learning: 1, familiar: 2, confident: 3, strong: 4, mastered: 5 }, prefix: true

  def review_due?
    practicing? && (next_review_at.nil? || next_review_at <= Time.zone.now)
  end

  def set_familiarity!(level)
    raise ArgumentError, "invalid familiarity" unless self.class.familiarities.key?(level)

    User.find(user_id).with_lock do
      reload
      now = Time.zone.now
      update!(familiarity: level, next_review_at: now + REVIEW_INTERVALS.fetch(self.class.familiarities.fetch(level)),
        last_reviewed_at: now, last_review_lesson: nil)
    end
  end

  # Only the final recall exercise schedules a word. Retries and older sessions
  # cannot advance it twice or overwrite a newer manual familiarity choice.
  def record_recall!(lesson:, remembered:)
    User.find(user_id).with_lock do
      reload
      started_at = lesson.review_started_at || lesson.created_at
      return unless practicing?
      return if last_review_lesson_id == lesson.id
      return if last_reviewed_at && last_reviewed_at > started_at
      return if next_review_at && next_review_at > started_at

      now = Time.zone.now
      level = remembered ? [ self.class.familiarities.fetch(familiarity) + 1, 5 ].min : 0
      update!(familiarity: level, next_review_at: now + (remembered ? REVIEW_INTERVALS.fetch(level) : 10.minutes),
        last_reviewed_at: now, last_review_lesson: lesson)
    end
  end

  def practising? = practicing?
  def paused? = !practicing?

  def token = phrase_token
  def phrase = phrase_token.phrase
  def source_language = phrase.l1
  def translation_language = language
  def word = phrase_token.original_text
  def translation
    candidate = token_translation
    candidate.translation if phrase_token.usable_translation?(candidate)
  end
  def context = phrase.text_l1.to_s

  def before
    return context if span.nil?

    context[0...span.first].to_s
  end

  def mark
    return "" if span.nil?

    context[span.first..span.last].to_s
  end

  def after
    return "" if span.nil?

    context[(span.last + 1)..].to_s
  end

  def source
    return CUSTOM_SOURCE if custom?
    return @resolved_source if defined?(@resolved_source)

    phrase.medium&.lessons&.first&.course&.name
  end

  def custom? = phrase.custom?
  def searchable = [ word, translation, context ].compact.join(" ").downcase

  def token_translation
    phrase_token.token_translations.find { |row| row.language_id == language_id } ||
      phrase_token.token_translations.find_by(language_id: language_id)
  end

  class << self
    def with_sources(records)
      sources = sources_for(records)
      records.each { |record| record.resolved_source = sources[record.phrase.medium_id] }
    end

    def create_custom!(user:, sentence:, language:, token_range:, translation:, translation_language: nil)
      sentence = sentence.to_s.split.join(" ")
      translation = translation.to_s.strip
      translation_language ||= Current.translation_language

      validate_custom_input!(sentence:, language:, token_range:, translation:, translation_language:)
      start_index, end_index = custom_span(sentence, token_range)
      raise InputError.new(:selection_required) unless start_index

      save_custom_span!(user:, sentence:, language:, span: [ start_index, end_index ],
        translation:, translation_language:)
    end

    # The shared core of every user-owned save: a phrase this user owns, an
    # inclusive character span inside it, and what that span means. The
    # Add-a-word picker reaches it through whitespace-token indexes; the
    # Dictionary reaches it with the span of its highlighted example word.
    #
    # `sentence_translation`, when the caller already has one (the Dictionary's
    # example translation), is stored instead of asking a model for it later.
    def save_custom_span!(user:, sentence:, language:, span:, translation:, translation_language:, sentence_translation: nil)
      start_index, end_index = span

      # Serialize custom saves for this owner so concurrent requests cannot
      # both create the same phrase before either transaction commits.
      User.find(user.id).with_lock do
        phrase = user.custom_phrases.order(:id).find_or_create_by!(l1: language, text_l1: sentence)
        token = phrase.phrase_tokens.find_or_create_by!(
          l1_start_index: start_index,
          l1_end_index: end_index,
          index_type: :character_index
        )
        token.token_translations.create_with(translation:).find_or_create_by!(language: translation_language)
        saved = user.phrase_token_users.create_with(language: translation_language).find_or_create_by!(phrase_token: token)
        unless phrase.phrase_translations.exists?(language: translation_language)
          if sentence_translation.present? && language != translation_language
            phrase.phrase_translations.create!(language: translation_language, text: sentence_translation.strip)
          else
            TranslateCustomPhraseJob.perform_later(phrase.id, translation_language.id)
          end
        end
        saved
      end
    end

    private

    def sources_for(records)
      media_ids = records.filter_map { |record| record.phrase.medium_id }.uniq
      return {} if media_ids.empty?

      Lesson.where(medium_id: media_ids).where.not(course_id: nil)
        .includes(:course).order(:order, :id)
        .each_with_object({}) { |lesson, sources| sources[lesson.medium_id] ||= lesson.course&.name }
    end

    def validate_custom_input!(sentence:, language:, token_range:, translation:, translation_language:)
      raise InvalidInput, "phrase language is missing" if language.blank?
      raise InvalidInput, "translation language is missing" if translation_language.blank?
      raise InputError.new(:sentence_required) if sentence.blank?
      raise InputError.new(:selection_required) if token_range.blank?
      raise InputError.new(:translation_required) if translation.blank?
      raise InvalidInput, "token range is invalid" unless valid_token_range?(sentence, token_range)
    end

    def valid_token_range?(sentence, token_range)
      return false unless token_range.respond_to?(:first) && token_range.respond_to?(:last)

      first_index = token_range.first
      last_index = token_range.last
      first_index.is_a?(Integer) && last_index.is_a?(Integer) &&
        first_index >= 0 && first_index <= last_index && last_index < sentence.split.length
    end

    def custom_span(sentence, token_range)
      words = sentence.split
      first_index = token_range.first
      last_index = token_range.last
      start_offset = first_index.zero? ? 0 : words.first(first_index).join(" ").length + 1
      end_offset = words.first(last_index).join(" ").length + (last_index.zero? ? 0 : 1) + words[last_index].length - 1

      picked = sentence[start_offset..end_offset].to_s
      leading = picked[LEADING_JUNK]&.length.to_i
      trailing = picked[TRAILING_JUNK]&.length.to_i
      return if leading + trailing >= picked.length

      [ start_offset + leading, end_offset - trailing ]
    end
  end

  private

  def span
    return @span if defined?(@span)

    start_index = phrase_token.l1_start_character_index
    end_index = phrase_token.l1_end_character_index
    @span = if start_index.nil? || end_index.nil? || start_index.negative? || end_index >= context.length || start_index > end_index
      nil
    else
      [ start_index, end_index ]
    end
  end

  def pin_available_language
    return if language.present? || phrase_token.nil?

    translations = phrase_token.token_translations.includes(:language).to_a
    preferred = translations.find do |translation|
      translation.language_id == Current.translation_language_id
    end
    self.language = (preferred || translations.first)&.language
  end

  def refresh_review_lesson
    return if user.destroyed?

    language = phrase_token.phrase.l1
    user.refresh_review_lesson!(language)
  end
end
