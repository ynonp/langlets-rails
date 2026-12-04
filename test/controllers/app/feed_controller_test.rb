require "test_helper"

module App
  class FeedControllerTest < ActionDispatch::IntegrationTest
    include Devise::Test::IntegrationHelpers

    NATIVE = { "User-Agent" => "LangletsNative" }.freeze
    WEB = { "User-Agent" => "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)" }.freeze

    setup do
      @user = User.create!(email: "feed@example.com", password: "password123", confirmed_at: Time.zone.now)
      @other = User.create!(email: "feed-other@example.com", password: "password123", confirmed_at: Time.zone.now)
      @spanish = languages(:spanish)
      @english = languages(:english)

      @enrolled = build_course!(owner: @user, slug: "feed-enrolled", video_id: "kJQP7kiw5Fk")
      Enrollment.create!(user: @user, course: @enrolled, source: :library)

      @imported = build_course!(owner: @other, slug: "feed-imported", video_id: "dQw4w9WgXcQ")
      @user.import_requests.create!(youtube_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
                                    youtube_video_id: "dQw4w9WgXcQ", clip_language: "Spanish", translation_language: "English",
                                    status: :ready, course: @imported)
      # A finished import lands in the importer's own Channel, which is what
      # makes it readable to them.
      publish_covering_the_credit(@user.provision_default_channel!, @imported)

      @stranger = build_course!(owner: @other, slug: "feed-stranger", video_id: "9bZkp7q19f0")

      sign_in @user
    end

    def build_course!(owner:, slug:, video_id:)
      url = "https://www.youtube.com/watch?v=#{video_id}"
      medium = Medium.create!(url: url, language: @spanish)
      course = create_translated_course!(name: slug.titleize, slug: slug, main_media_url: url,
                                         youtube_video_id: video_id, language: @spanish,
                                         translation_language: @english, user: owner, status: :published)
      publish_covering_the_credit(owner.provision_default_channel!, course)
      Lesson.create!(course: course, medium: medium, user: owner, slug: "#{slug}-1", name: "L1", order: 0)

      first = Phrase.create!(medium: medium, l1: @spanish, text_l1: "Hola amigo", timestamp: "00:02")
      first.phrase_translations.create!(language: @english, text: "Hello friend")
      Phrase.create!(medium: medium, l1: @spanish, text_l1: "Adiós", timestamp: "00:05")
      course
    end

    test "the feed is the user's own library: imports and enrollments, nothing else" do
      get app_feed_path, headers: NATIVE

      assert_response :success
      slugs = css_select("[data-testid=feed-slide]").map { |slide| slide["data-subtitles-url"][%r{/app/feed/([^/]+)/}, 1] }
      assert_equal %w[feed-enrolled feed-imported], slugs.sort
    end

    test "feed renders five cards at a time without repeating within a round" do
      9.times do |index|
        course = build_course!(owner: @user, slug: "feed-page-#{index}", video_id: format("P%010d", index))
        Enrollment.create!(user: @user, course: course, source: :library)
      end

      get app_feed_path, headers: NATIVE

      assert_response :success
      first_ids = css_select("[data-testid=feed-slide]").map { |slide| slide["data-video-id"] }
      assert_equal 5, first_ids.size

      next_url = css_select("[data-feed-next-url-value]").first["data-feed-next-url-value"]
      batches = [first_ids]
      [5, 1, 5].each do |size|
        get next_url, headers: NATIVE

        assert_response :success
        page = response.parsed_body
        cards = Nokogiri::HTML.fragment(page.fetch("html")).css("[data-testid=feed-slide]")
        assert_equal size, cards.size
        batches << cards.map { |card| card["data-video-id"] }
        next_url = page.fetch("next_url")
      end

      assert_equal 11, batches.first(3).flatten.uniq.size
      assert_not_equal batches[2].last, batches[3].first
    end

    test "a feed cursor is scoped to the signed-in user" do
      get app_feed_path, headers: NATIVE
      next_url = css_select("[data-feed-next-url-value]").first["data-feed-next-url-value"]

      sign_in @other
      get next_url, headers: NATIVE

      assert_response :not_found
    end

    test "each slide links to practice" do
      get app_feed_path, headers: NATIVE

      lesson = @enrolled.lessons.first
      assert_select "a[data-testid=feed-practice][href=?]", course_lesson_path(@enrolled, lesson)
    end

    test "practice resumes at the first unfinished lesson" do
      medium = @enrolled.lessons.first.medium
      second = Lesson.create!(course: @enrolled, medium: medium, user: @user, slug: "feed-enrolled-2", name: "L2", order: 1)
      LessonUser.create!(user: @user, lesson: @enrolled.lessons.find_by!(order: 0))

      get app_feed_path, headers: NATIVE

      assert_select "a[data-testid=feed-practice][href=?]", course_lesson_path(@enrolled, second)
    end

    test "an empty library shows the empty state" do
      Enrollment.where(user: @user).delete_all
      ImportRequest.where(user: @user).delete_all

      get app_feed_path, headers: NATIVE

      assert_response :success
      assert_select "[data-testid=feed-empty]"
      assert_select "[data-testid=feed-slide]", count: 0
    end

    test "browsers are sent away like every other native screen" do
      get app_feed_path, headers: WEB

      assert_redirected_to root_path
    end

    test "subtitles return timed phrases with translations" do
      get app_feed_subtitles_path(course_slug: @enrolled.slug, format: :json), headers: NATIVE

      assert_response :success
      body = response.parsed_body
      assert_in_delta 2.0, body["start"]
      assert_equal [ "Hola amigo", "Adiós" ], body["phrases"].map { |row| row["text"] }
      assert_equal "Hello friend", body["phrases"].first["translation"]
      assert_in_delta 5.0, body["phrases"].first["end"]
      assert_in_delta 9.0, body["end"]
    end

    test "subtitles are only served for courses in the user's library" do
      get app_feed_subtitles_path(course_slug: @stranger.slug, format: :json), headers: NATIVE

      assert_response :not_found
    end
  end
end
