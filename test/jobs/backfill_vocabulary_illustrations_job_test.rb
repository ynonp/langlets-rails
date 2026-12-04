require "test_helper"

class BackfillVocabularyIllustrationsJobTest < ActiveJob::TestCase
  setup do
    @user = User.create!(email: "illustration-backfill@example.com", password: "password123", confirmed_at: Time.zone.now)
    @english = languages(:english)
    @spanish = languages(:spanish)
    @entry = save_word("hello", "hola")
  end

  test "enqueues only saved words without video or an existing illustration" do
    illustrated = save_word("night", "noche")
    attach_image(illustrated)
    dictionary_entry = save_word("world", "mundo")
    attach_image(dictionary_lookup(dictionary_entry, :drawn))
    medium = Medium.create!(url: "https://www.youtube.com/watch?v=sourcevideo", language: @english)
    phrase = Phrase.create!(medium: medium, l1: @english, text_l1: "moon", timestamp: "00:01")
    token = phrase.phrase_tokens.create!(l1_start_index: 0, l1_end_index: 0)
    @user.phrase_token_users.create!(phrase_token: token, language: @spanish)

    clear_enqueued_jobs
    assert_enqueued_jobs 1, only: IllustrateVocabularyEntryJob do
      assert_enqueued_with(job: IllustrateVocabularyEntryJob, args: [ @entry.id ]) do
        BackfillVocabularyIllustrationsJob.perform_now
      end
    end
  end

  test "generates once and attaches the WebP to the saved entry" do
    scenes = []
    generator = ->(scene) { scenes << scene; "illustration bytes" }

    assert_no_enqueued_jobs(only: BuildReviewLessonJob) do
      Dictionary::Media.stub(:illustrate, generator) do
        2.times { IllustrateVocabularyEntryJob.perform_now(@entry.id) }
      end
    end

    assert_equal 1, scenes.size
    assert_includes scenes.first, "hola"
    assert_equal "illustration bytes", @entry.reload.illustration.download
  end

  test "is registered for a daily production run" do
    recurring = YAML.safe_load_file(Rails.root.join("config/recurring.yml"))
    assert_equal({ "class" => "BackfillVocabularyIllustrationsJob", "schedule" => "every day at 6:30am" },
      recurring.fetch("production").fetch("backfill_vocabulary_illustrations"))
  end

  test "waits for a current dictionary drawing and retries failed generations on a later run" do
    lookup = dictionary_lookup(@entry, :drawing)
    generator = ->(_scene) { raise Dictionary::Media::Error, "temporary error" }

    Dictionary::Media.stub(:illustrate, ->(*) { flunk "Dictionary image is still drawing" }) do
      IllustrateVocabularyEntryJob.perform_now(@entry.id)
    end

    lookup.illustration_unavailable!
    Dictionary::Media.stub(:illustrate, generator) do
      IllustrateVocabularyEntryJob.perform_now(@entry.id)
    end
    assert_not @entry.reload.illustration.attached?
    assert PhraseTokenUser.missing_review_illustration.exists?(@entry.id)
  end

  private

  def save_word(word, translation)
    PhraseTokenUser.create_custom!(user: @user, sentence: word, language: @english,
      token_range: 0..0, translation: translation, translation_language: @spanish)
  end

  def dictionary_lookup(entry, illustration_status)
    @user.dictionary_lookups.create!(query: entry.word, target_language: @english,
      native_language: @spanish, phrase_token: entry.phrase_token,
      status: :ready, illustration_status: illustration_status)
  end

  def attach_image(record)
    record.illustration.attach(io: StringIO.new("image"), filename: "word.webp", content_type: "image/webp")
  end
end
