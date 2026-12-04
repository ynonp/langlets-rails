class IllustrateVocabularyEntryJob < ApplicationJob
  queue_as :vocabulary_illustrations
  limits_concurrency key: ->(entry_id) { entry_id }, on_conflict: :discard, duration: 10.minutes

  discard_on ActiveRecord::RecordNotFound

  def perform(entry_id)
    entry = PhraseTokenUser.missing_review_illustration.find_by(id: entry_id)
    return unless entry

    pending_dictionary_image = DictionaryLookup.ready.illustration_drawing
      .where(user_id: entry.user_id, phrase_token_id: entry.phrase_token_id, native_language_id: entry.language_id)
      .exists?(updated_at: 10.minutes.ago..)
    return if pending_dictionary_image

    word = entry.word
    translation = entry.translation
    return if word.blank? || translation.blank?

    scene = "Illustrate the meaning of the word #{word.inspect}, translated as #{translation.inspect}. " \
      "Use this example to disambiguate the meaning: #{entry.context.first(300).inspect}."
    image = Dictionary::Media.illustrate(scene)
    io = StringIO.new(image)
    blob = ActiveStorage::Blob.create_after_unfurling!(io: io,
      filename: "vocabulary-#{entry.id}.webp", content_type: "image/webp", identify: false)
    blob.upload_without_unfurling(io)

    attached = entry.with_lock do
      next false unless PhraseTokenUser.missing_review_illustration.exists?(entry.id)
      next false unless entry.word == word && entry.translation == translation

      entry.illustration = blob
      entry.save!
    end
  rescue Dictionary::Media::Error, Net::ReadTimeout, Net::OpenTimeout, SocketError => error
    Rails.logger.warn("[VocabularyEntry #{entry_id}] illustration failed: #{error.message}")
  ensure
    blob&.purge_later unless attached
  end
end
