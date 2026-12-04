class BackfillVocabularyIllustrationsJob < ApplicationJob
  queue_as :default

  def perform
    PhraseTokenUser.missing_review_illustration.find_each do |entry|
      IllustrateVocabularyEntryJob.perform_later(entry.id)
    end
  end
end
