module Activities
  class LearnSentenceBySentenceActivity < MatchPhrasesActivity
    def activity_params
      super.merge(sentence_by_sentence: true)
    end

    def partial_name
      "activities/match_phrases_activity"
    end

    private

    def question_phrases
      ordered_phrases
    end
  end
end
