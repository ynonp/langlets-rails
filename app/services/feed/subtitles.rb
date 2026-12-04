module Feed
  # The subtitle track one Feed slide plays against: each phrase with its
  # translation and the [start, end) window it is on screen for, plus the
  # segment of the video worth looping.
  #
  # Timing follows the full player (FullPlayerController): a phrase ends at its
  # latest timed word when word timing exists, otherwise at the next phrase's
  # start. The segment runs from the first phrase to the latest timed word (or
  # the last phrase's end for legacy courses), so the loop never cuts the final
  # word off.
  class Subtitles
    # How long a legacy final phrase (no word timing, nothing after it) stays up.
    LAST_PHRASE_FALLBACK_SECONDS = 4.0

    def initialize(phrases)
      @phrases = phrases.sort_by { |phrase| Phrase.timestamp_to_seconds(phrase.timestamp) }
    end

    def as_json(*)
      rows = @phrases.each_with_index.map do |phrase, index|
        start = Phrase.timestamp_to_seconds(phrase.timestamp)
        {
          id: phrase.id,
          start: start,
          end: phrase_end(phrase, index, start),
          text: phrase.text_l1,
          translation: phrase.text_l2
        }
      end

      {
        start: rows.first&.dig(:start) || 0.0,
        end: segment_end(rows),
        l1_rtl: @phrases.first&.l1&.rtl || false,
        l2_rtl: @phrases.first&.l2&.rtl || false,
        phrases: rows
      }
    end

    private

    def phrase_end(phrase, index, start)
      latest_token_end(phrase) ||
        @phrases[index + 1]&.then { |following| Phrase.timestamp_to_seconds(following.timestamp) } ||
        start + LAST_PHRASE_FALLBACK_SECONDS
    end

    def latest_token_end(phrase)
      phrase.phrase_tokens.filter_map(&:end_timestamp_seconds).max
    end

    def segment_end(rows)
      token_end = @phrases.filter_map { |phrase| latest_token_end(phrase) }.max
      token_end || rows.last&.dig(:end) || 0.0
    end
  end
end
