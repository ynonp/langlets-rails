require "test_helper"

module App
  # Smoke coverage for the mobile app screens and their web access rules.
  class ScreensTest < ActionDispatch::IntegrationTest
    include Devise::Test::IntegrationHelpers

    NATIVE = { "User-Agent" => "LangletsNative" }.freeze
    WEB = { "User-Agent" => "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)" }.freeze

    SCREENS = {
      "Home" => "/app",
      "Started videos" => "/app/started_courses",
      "Library" => "/app/library",
      "Vocabulary" => "/app/vocabulary",
      "Add vocabulary" => "/app/vocabulary/new",
      "Create" => "/app/import_requests/new"
    }.freeze

    setup do
      @user = User.create!(email: "screens@example.com", password: "password123", confirmed_at: Time.zone.now)
      @spanish = languages(:spanish)
      @english = languages(:english)
      @medium = Medium.create!(url: "https://www.youtube.com/watch?v=kJQP7kiw5Fk",
                               language: @spanish)
      @course = create_translated_course!(name: "Despacito", slug: "despacito-x", main_media_url: @medium.url,
                               youtube_video_id: "kJQP7kiw5Fk", language: @spanish,
                               translation_language: @english, user: @user, status: :published)
      @user.provision_default_channel!.publish!(@course)
      Lesson.create!(course: @course, medium: @medium, user: @user, slug: "l1", name: "L1", order: 0)
      Enrollment.create!(user: @user, course: @course, source: :imported, last_practiced_at: 1.hour.ago)
      sign_in @user
    end

    # Screen fixtures represent content already contributed to the signed-in
    # user's Channel; Course creator ownership alone is no longer Library
    # authority.
    def create_translated_course!(**attributes)
      course = super
      publish_covering_the_credit(attributes.fetch(:user).provision_default_channel!, course)
      course
    end

    test "every screen renders for the native app" do
      SCREENS.each do |name, path|
        get path, headers: NATIVE
        assert_response :success, "#{name} (#{path}) returned #{response.status}"
      end
    end

    test "a daily langlets push routed by an older iOS build opens the daily page" do
      notification = @user.notifications.create!(kind: :daily_challenge, url: "/daily_challenge", data: { "day" => 11 })
      payload = Push::Notifier.new(notification).payload.fetch(:custom_payload)
      assert_equal "/daily_challenge", payload.fetch(:url)
      assert_equal Notification::DAILY_LANGLET_DEEP_LINK, payload.fetch(:course_slug)

      get app_home_path, params: { just_imported: payload.fetch(:course_slug) }, headers: NATIVE
      assert_redirected_to daily_challenge_path
      follow_redirect!(headers: NATIVE.dup)
      assert_response :success
      assert_select "h1", text: I18n.t("daily_challenge.today_title")
    end

    test "course ready push keeps its existing home destination" do
      notification = @user.notifications.create!(kind: :course_ready, url: "/courses/#{@course.slug}", data: { "course_slug" => @course.slug })
      assert_equal @course.slug, Push::Notifier.new(notification).payload.dig(:custom_payload, :course_slug)
      get app_home_path, params: { just_imported: @course.slug }, headers: NATIVE
      assert_response :success
    end

    test "native home and library render a course with no thumbnail metadata" do
      @course.update!(main_media_url: "https://www.tiktok.com/@example/video/1234567890123456789",
        youtube_video_id: "1234567890123456789", thumbnail_url: nil)
      @user.import_requests.create!(youtube_url: @medium.url, youtube_video_id: "kJQP7kiw5Fk",
        clip_language: "Spanish", translation_language: "English", title: @course.name,
        status: :ready, course: @course)

      get app_home_path, headers: NATIVE
      assert_response :success
      assert_select 'img[src="/course-placeholder.svg"]', minimum: 1
      assert_select 'a[href=?]', course_path(@course), minimum: 1

      get app_library_path, headers: NATIVE
      assert_response :success
      assert_select 'img[src="/course-placeholder.svg"]', minimum: 1
    end

    test "screens render with an empty account" do
      Enrollment.delete_all

      SCREENS.each do |name, path|
        get path, headers: NATIVE
        assert_response :success, "#{name} (#{path}) returned #{response.status} with no content"
      end
    end

    test "a web browser can open Add Video" do
      get "/app/import_requests/new", headers: WEB
      assert_response :success
    end

    # Individual credits are not sold any more, so the sheet that sold them is
    # gone rather than merely emptied. Its callers all point at the Pro paywall.
    test "the credits screen no longer exists" do
      get "/app/credits", headers: NATIVE

      assert_response :not_found
    end

    test "the web Create tab opens Add Video instead of a dedicated queue" do
      request = @user.import_requests.create!(
        youtube_url: "https://www.youtube.com/watch?v=webqueueaaa", youtube_video_id: "webqueueaaa",
        clip_language: "Spanish", translation_language: "English",
        title: "Responsive queue item with a production-length title that must never widen the desktop grid " * 3,
        status: :queued
      )

      get new_app_import_request_path, headers: WEB

      assert_response :success
      assert_select "body[data-layout='primary-web']"
      assert_select "nav[data-testid='primary-web-header']", count: 1
      assert_select "[data-testid='web-add-video']"
      assert_select "[data-import-request-status]", count: 0
      assert_select "nav a[href=?][aria-current=page]", new_app_import_request_path, text: "Create"
    end

    test "native Library uses the same filters and course-shaped progress cards" do
      @user.import_requests.create!(
        youtube_url: "https://www.youtube.com/watch?v=nativelib01", youtube_video_id: "nativelib01",
        clip_language: "Spanish", translation_language: "English",
        title: "Native Library Import", status: :queued
      )

      get app_library_path, headers: NATIVE

      assert_response :success
      assert_select "a[href=?]", app_library_path(filter: "pending"), text: "Pending"
      assert_select "a[href=?]", app_library_path(filter: "my_imports"), text: "My imports"
      assert_select "a", text: "Failed", count: 0
      assert_select "[data-import-request-status=queued]", text: /Native Library Import/
      assert_select "[style='width: 0%']"
    end

    test "native Library shows published items by course creation time, newest first" do
      @course.update_column(:created_at, 3.days.ago)
      newer = create_translated_course!(
        name: "Newest Course", slug: "newest-course",
        main_media_url: "https://www.youtube.com/watch?v=newestaaaaa",
        youtube_video_id: "newestaaaaa", language: @spanish,
        translation_language: @english, user: @user, status: :published
      )
      newer.update_column(:created_at, 1.day.ago)

      get app_library_path, headers: NATIVE

      assert_response :success
      results = css_select("turbo-frame#library-results").first.to_html
      assert_match(/Newest Course.*Despacito/m, results)
    end

    test "native language changes keep English-fallback courses in Home and Library" do
      @user.update!(preferences: @user.preferences.merge("native_language" => "he"))

      get app_home_path, headers: NATIVE
      assert_response :success
      assert_match "Despacito", response.body

      get app_library_path, headers: NATIVE
      assert_response :success
      assert_select "a[href=?]", course_path(@course), text: "Despacito"
    end

    test "Hebrew native Home localizes instructional copy and keeps its menu on screen" do
      @user.update!(preferences: @user.preferences.merge("native_language" => "he"))
      phrase = create_translated_phrase!(
        medium: @medium, l1: @spanish, l2: @english,
        text_l1: "Hola", text_l2: "Hello", timestamp: "00:00:01"
      )
      token = create_translated_token!(
        phrase: phrase, l1_start_index: 0, l1_end_index: 3,
        index_type: :character_index, translation: "Hello"
      )
      @user.saved_phrase_tokens << token
      ReviewLessonBuilder.new(@user, language_code: @spanish.iso_name).build!

      get app_home_path, headers: NATIVE

      assert_response :success
      assert_select "html[lang=he][dir=rtl]"
      assert_select "[data-testid=app-profile-menu] > div.end-0.text-start", count: 1
      assert_select "[data-testid=app-profile-menu] > div.right-0", count: 0
      assert_select "[data-testid=daily-vocab-review]", text: /החזרה היומית על אוצר המילים/
      assert_select "[data-testid=daily-vocab-banner]", text: /מילה אחת לחזרה/
      assert_no_match(/Daily vocabulary review|word due/, response.body)
    end

    test "learning a Library course updates its card and refreshes Home through a Turbo Stream" do
      @user.enrollments.find_by!(course: @course).destroy!

      post app_enrollments_path(course_slug: @course.slug), headers: NATIVE.merge(
        "Accept" => "text/vnd.turbo-stream.html"
      )

      assert_response :success
      assert_equal "text/vnd.turbo-stream.html", response.media_type
      assert @user.enrollments.exists?(course: @course, source: :library)
      assert_select "turbo-stream[action='replace'][target=?]", dom_id(@course, :library_card) do
        assert_select "template", text: /On your Home/
      end
      assert_select "turbo-stream[action='refresh_native_tab'][tab='home']", count: 1
    end

    test "a web browser cannot invoke the native cross-tab enrollment stream" do
      @user.enrollments.find_by!(course: @course).destroy!

      assert_no_difference -> { @user.enrollments.count } do
        post app_enrollments_path(course_slug: @course.slug), headers: WEB.merge(
          "Accept" => "text/vnd.turbo-stream.html"
        )
      end

      assert_redirected_to root_path
    end

    test "the Library hides import status pills with no matching requests" do
      get app_library_path, headers: NATIVE

      assert_response :success
      assert_select "a", text: "Pending", count: 0
      assert_select "a", text: "Failed", count: 0
      assert_select "a", text: "My imports", count: 0

      get app_library_path(filter: "failed"), headers: NATIVE

      assert_response :success
      assert_select "a[aria-current=page]", text: "All"
      assert_select "a", text: "Failed", count: 0
    end

    test "the native Create tab directly renders the Add a video form" do
      @user.update!(credit_balance: 7)

      get new_app_import_request_path, headers: NATIVE

      assert_response :success
      assert_select "h1", text: "Add a video"
      assert_select ".app-scroll-pad[data-controller='add-video']"
      assert_select "input[data-add-video-target=input]"
      assert_match "7 credits left", response.body
      assert_match "share a YouTube or TikTok video directly to Langlets", response.body
      assert_select "#queue", count: 0
      assert_select "a[href=?]", new_app_import_request_path, text: /Add New/, count: 0
    end

    # The balance lives on the tab that spends it. Home is for what the user
    # already has, so its header keeps only the wordmark, streak, and avatar.
    test "Home does not show a credits pill" do
      get "/app", headers: NATIVE

      assert_response :success
      assert_select "[data-testid='app-profile-menu']"
      assert_select "#credits-pill", count: 0
    end

    test "Library no longer floats an add button" do
      get "/app/library", headers: NATIVE

      assert_response :success
      assert_select ".app-fab-offset", count: 0
    end

    # Add Video is the only shared route; Vocabulary has a separate `/vocabulary`
    # browser surface, so every Vocabulary route under `/app` stays native-only.
    SHARED_WITH_WEB = [ "/app/import_requests/new" ].freeze

    test "other app screens remain native-only" do
      (SCREENS.values - SHARED_WITH_WEB).each do |path|
        get path, headers: WEB
        assert_redirected_to root_path, "#{path} should be web-gated"
      end
    end

    test "a web browser can open Vocabulary and its add screen on web routes" do
      [ "/vocabulary", "/vocabulary/new" ].each do |path|
        get path, headers: WEB
        assert_response :success, "#{path} returned #{response.status} to a browser"
      end
    end

    # Iterating on this CSS in a simulator would be miserable.
    test "the ?native=1 escape hatch opens the screens in a browser" do
      get "/app?native=1", headers: WEB
      assert_response :success

      # Sticks for the session, so links keep working.
      get "/app/library", headers: WEB
      assert_response :success

      get "/app/library?native=0", headers: WEB
      assert_redirected_to root_path
    end

    test "signed-out app screens require sign in but onboarding is public" do
      sign_out @user

      get "/app", headers: NATIVE
      assert_redirected_to new_user_session_path(returnto: "/app")

      get onboarding_welcome_path, headers: NATIVE
      assert_response :success
    end

    test "signed-in native users reach Home without language onboarding" do
      reset!
      sign_in @user

      get "/app", headers: NATIVE
      assert_response :success
      assert_select "a[href=?]", daily_challenge_path, count: 0
    end

    test "signed-in language onboarding urls redirect to the challenge" do
      reset!
      sign_in @user

      get onboarding_language_path(returnto: "/app"), headers: NATIVE
      assert_redirected_to daily_challenge_path
    end

    # The one line this project adds to the web UI.
    test "native users land on the app home instead of the web index" do
      get "/", headers: NATIVE
      assert_redirected_to app_home_path
    end

    test "the web index still renders for browsers" do
      get "/", headers: WEB
      assert_response :success
    end

    test "the web index still renders for signed-out visitors" do
      sign_out @user

      get "/", headers: WEB
      assert_response :success
    end

    # "Lesson 16 of 16" with a full bar under "Continue" reads
    # as broken. The web's continue-learning list drops finished courses the same
    # way.
    test "Home drops finished courses from the pick-up-where-you-left-off list" do
      @course.lessons.each { |lesson| LessonUser.create!(lesson: lesson, user: @user) }

      get "/app", headers: NATIVE

      assert_response :success
      assert_no_match(/<h2[^>]*>Continue<\/h2>/, response.body)
    end

    test "Home keeps a part-finished course in the pick-up-where-you-left-off list" do
      second = Lesson.create!(course: @course, medium: @medium, user: @user,
                              slug: "l2", name: "L2", order: 1)
      LessonUser.create!(lesson: @course.lessons.first, user: @user)

      get "/app", headers: NATIVE

      assert_response :success
      assert_match "Continue", response.body
      assert_match "Lesson 2 of 2", response.body
      assert second.persisted?
    end

    test "Home shows the two latest courses with See all below them" do
      older_medium = Medium.create!(url: "https://www.youtube.com/watch?v=oldercourse1",
                                    language: @spanish)
      older_course = create_translated_course!(name: "Older Course", slug: "older-course",
                                    main_media_url: older_medium.url, youtube_video_id: "oldercourse1",
                                    language: @spanish, translation_language: @english,
                                    user: @user, status: :published)
      Lesson.create!(course: older_course, medium: older_medium, user: @user,
                     slug: "older-lesson", name: "Older lesson", order: 0)
      Enrollment.create!(user: @user, course: older_course, source: :library,
                         last_practiced_at: 2.hours.ago)

      latest_medium = Medium.create!(url: "https://www.youtube.com/watch?v=latestcours",
                                     language: @spanish)
      latest_course = create_translated_course!(name: "Latest Course", slug: "latest-course",
                                     main_media_url: latest_medium.url, youtube_video_id: "latestcours",
                                     language: @spanish, translation_language: @english,
                                     user: @user, status: :published)
      Lesson.create!(course: latest_course, medium: latest_medium, user: @user,
                     slug: "latest-lesson", name: "Latest lesson", order: 0)
      Enrollment.create!(user: @user, course: latest_course, source: :library,
                         last_practiced_at: 30.minutes.ago)

      get "/app", headers: NATIVE

      assert_response :success
      assert_select "[data-testid='keep-it-going']" do
        assert_select "div:first-child" do
          assert_select "h2", text: "Continue"
          assert_select "a[href=?]", app_started_courses_path, text: "See all", count: 1
        end
        assert_select "a[href=?]", app_started_courses_path, text: "See all", count: 1
        assert_select "a", text: /Latest Course/
        assert_select "a", text: /Despacito/
        assert_select "a", text: /Older Course/, count: 0
      end
    end

    test "Started videos shows every practiced course in recent order" do
      older_medium = Medium.create!(url: "https://www.youtube.com/watch?v=oldercourse1",
                                    language: @spanish)
      older_course = create_translated_course!(name: "Older Course", slug: "older-course",
                                    main_media_url: older_medium.url, youtube_video_id: "oldercourse1",
                                    language: @spanish, translation_language: @english,
                                    user: @user, status: :published)
      older_lesson = Lesson.create!(course: older_course, medium: older_medium, user: @user,
                                    slug: "older-lesson", name: "Older lesson", order: 0)
      older_enrollment = Enrollment.create!(user: @user, course: older_course, source: :library,
                                            last_practiced_at: 2.hours.ago)
      LessonUser.create!(user: @user, lesson: older_lesson)
      older_enrollment.update_column(:last_practiced_at, 2.hours.ago)

      unstarted = create_translated_course!(name: "Not Started", slug: "not-started",
                                 main_media_url: "https://www.youtube.com/watch?v=notstarted1",
                                 youtube_video_id: "notstarted1", language: @spanish,
                                 translation_language: @english, user: @user, status: :published)
      Enrollment.create!(user: @user, course: unstarted, source: :library)

      get "/app/started_courses", headers: NATIVE

      assert_response :success
      assert_select "h1", text: "Started videos"
      assert_match(/Despacito.*Older Course/m, response.body)
      assert_no_match "Not Started", response.body
      assert_select "a[href=?]", course_path(older_course), text: /Older Course/
    end

    test "Home with no enrollments still previews the latest Library imports" do
      Enrollment.delete_all

      get "/app", headers: NATIVE

      assert_response :success
      assert_select "[data-testid='no-langlets']", text: /No langlets yet\. Share any video in Spanish, French, Hebrew, Arabic, German or Russian/
      assert_select "form[action^='/app/import_requests/new']", count: 0
      assert_select "input[name='url']", count: 0
      assert_select "[data-testid='latest-imports']" do
        assert_select "h2", text: "Latest imports"
        assert_select "a[href=?]", course_path(@course), text: "Despacito"
      end
      assert_no_match(/<h2[^>]*>Continue<\/h2>/, response.body)
    end

    test "Home shows the four newest Library imports and View all selects the Library tab" do
      @course.update_column(:created_at, 10.days.ago)
      courses = 5.times.map do |index|
        course = create_translated_course!(
          name: "Import #{index}", slug: "import-#{index}",
          main_media_url: "https://www.youtube.com/watch?v=import#{index}aaaaa",
          youtube_video_id: "import#{index}aaaaa", language: @spanish,
          translation_language: @english, user: @user, status: :published
        )
        course.update_column(:created_at, (5 - index).days.ago)
        course
      end

      get "/app", headers: NATIVE

      assert_response :success
      assert_select "[data-testid='latest-imports']" do
        assert_select "h2", text: "Latest imports"
        assert_select "a[href=?][data-controller='bridge--tab-refresh'][data-action='click->bridge--tab-refresh#select'][data-bridge--tab-refresh-tab-param='library']",
                      app_library_path, text: "View all"
        courses.last(4).each do |course|
          assert_select "a[href=?]", course_path(course), text: course.name
        end
        assert_select "a[href=?]", course_path(courses.first), count: 0
        assert_select "a[href=?]", course_path(@course), count: 0
        assert_match(/Import 4.*Import 3.*Import 2.*Import 1/m, css_select("[data-testid='latest-imports']").first.to_html)
      end
    end

    test "Home includes unenrolled Library courses in Latest imports" do
      course = create_translated_course!(name: "Bailando", slug: "bailando-x", main_media_url: "https://www.youtube.com/watch?v=bailandoaaa",
                     youtube_video_id: "bailandoaaa", language: @spanish,
                     translation_language: @english, user: @user, status: :published)

      get "/app", headers: NATIVE

      assert_response :success
      assert_select "[data-testid='latest-imports'] a[href=?]", course_path(course), text: "Bailando"
      assert_select "form[action=?]", app_enrollments_path(course_slug: course.slug), text: /Learn this/
    end

    test "Home shows the empty message when every account course is finished" do
      @course.lessons.each { |lesson| LessonUser.create!(lesson: lesson, user: @user) }

      get "/app", headers: NATIVE

      assert_response :success
      assert_select "[data-testid='no-langlets']"
      assert_select "[data-testid='keep-it-going'] a[href=?]", course_path(@course), count: 0
      assert_select "[data-testid='latest-imports'] a[href=?]", course_path(@course), text: "Despacito"
    end

    test "public courses stay out of Library but appear on Home after enrollment" do
      owner = User.create!(email: "unlisted-owner@example.com", password: "password123", confirmed_at: Time.zone.now)
      public_course = Course.create!(
        name: "Unlisted Public Video", slug: "unlisted-public-video",
        main_media_url: "https://www.youtube.com/watch?v=unlistedpub",
        youtube_video_id: "unlistedpub", language: @spanish, user: owner, status: :published
      )
      public_channel = owner.default_channel
      public_channel.update!(visibility: :public)
      publish_covering_the_credit(public_channel, public_course)
      Lesson.create!(course: public_course, user: owner, name: "Public lesson", slug: "public-lesson", order: 0)

      get app_library_path, headers: NATIVE
      assert_response :success
      assert_no_match "Unlisted Public Video", response.body

      Enrollment.create!(user: @user, course: public_course, source: :library, last_practiced_at: 1.minute.ago)
      get app_home_path, headers: NATIVE
      assert_response :success
      assert_match "Unlisted Public Video", response.body
    end

    test "Home uses the main media URL for legacy course thumbnails like the web app" do
      @user.enrollments.find_by!(course: @course).update!(last_practiced_at: nil)
      @course.update_column(:youtube_video_id, nil)

      get "/app", headers: NATIVE

      assert_response :success
      assert_select "img[src='https://img.youtube.com/vi/kJQP7kiw5Fk/hqdefault.jpg']"
      assert_no_match %r{img\.youtube\.com/vi//}, response.body
    end

    test "Home shows an enrolled course and the credit balance" do
      get "/app", headers: NATIVE

      assert_select "a", text: /Start Course|Despacito/
      assert_match "langlets", response.body
      assert_match @user.credit_balance.to_s, response.body
    end

    # The Pro row is a block notice, not a standing advertisement: it only has
    # something true to say once the account cannot import at all.
    test "Home hides the Pro upsell while the user still has credits" do
      @user.update!(credit_balance: 900)

      get "/app", headers: NATIVE

      assert_response :success
      assert_select "[data-testid='pro-upsell']", count: 0
    end

    test "Home shows the Pro upsell with a clear CTA at zero credits" do
      @user.update!(credit_balance: 0)

      get "/app", headers: NATIVE

      assert_response :success
      assert_select "a[data-testid='pro-upsell'][href=?]", app_pro_path do
        assert_select "p", text: "Upgrade to Pro to import more content"
        assert_select "span", text: "Upgrade to Pro"
      end
      # The keys used to sit under `home.index` while the partial looked them up
      # lazily, which rendered Rails' humanised key names instead.
      assert_no_match "translation missing", response.body
    end

    test "Home shows the subscribed row instead of the upsell for Pro users" do
      @user.update!(credit_balance: 0)
      Subscription.create!(user: @user,
                           product_id: Apple::SubscriptionPlans.yearly.product_id,
                           plan: :yearly, status: :active,
                           original_transaction_id: "2000000333333333",
                           purchased_at: Time.zone.now, expires_at: 1.year.from_now)

      get "/app", headers: NATIVE

      assert_response :success
      assert_select "[data-testid='pro-upsell']", count: 0
      assert_match "Langlets Pro", response.body
      assert_match "ACTIVE", response.body
    end

    test "Home shows only the current user's playlists" do
      own_playlist = Playlist.create!(name: "Road Trip Songs", slug: "road-trip-songs", user: @user)
      own_playlist.courses << @course
      empty_playlist = Playlist.create!(name: "Empty Favorites", slug: "empty-favorites", user: @user)
      Playlist.create!(name: "Featured Songs", slug: "featured-songs", published: true)
      other_user = User.create!(email: "other@example.com", password: "password123", confirmed_at: Time.zone.now)
      Playlist.create!(name: "Someone Else's Mix", slug: "someone-elses-mix", user: other_user)

      get "/app", headers: NATIVE

      assert_response :success
      assert_select "h2", text: "Your playlists"
      assert_select "a[href=?]", playlist_path(own_playlist), text: /Road Trip Songs.*1 song/m
      assert_select "a[href=?]", playlist_path(empty_playlist), text: /Empty Favorites.*0 songs/m
      assert_no_match "Featured Songs", response.body
      assert_no_match "Someone Else's Mix", response.body
    end

    test "Home profile menu exposes profile, word practice, and logout" do
      phrase = create_translated_phrase!(medium: @medium, l1: @spanish, l2: @english,
                              text_l1: "Hola", text_l2: "Hello", timestamp: "00:00:01")
      token = create_translated_token!(phrase: phrase, l1_start_index: 0, l1_end_index: 3,
                                       index_type: :character_index, translation: "Hello")
      @user.saved_phrase_tokens << token

      get "/app", headers: NATIVE

      assert_response :success
      assert_select "details[data-testid='app-profile-menu'][data-controller='profile-menu']" do
        assert_select "[data-action='click@document->profile-menu#close']"
        assert_select "summary[aria-label='Open profile menu']", text: "S"
        assert_select "a[href=?][data-action='click->profile-menu#dismiss']", profile_path,
                      text: "Profile"
        assert_select "a[href=?]", invitations_path, count: 0
        assert_select "a.block.w-full.text-start[href=?]", review_lessons_path(language_code: @spanish.iso_name),
                      text: "Practice Words (#{@spanish.iso_name})"
        assert_select "a[href=?][data-turbo-method='delete']",
                      destroy_user_session_path(returnto: app_home_path), text: "Logout"
      end
    end

    # A tab root has no back arrow, so the avatar is the only way off it to
    # Notifications, Profile or Sign out. Library and Create shipped without one
    # because the menu lived inside a header only Home rendered; both were dead
    # ends. One shared header on every root is what keeps that from recurring.
    test "all four tab roots carry the profile menu and zero streak" do
      [ app_home_path, app_library_path, app_vocabulary_entries_path, new_app_import_request_path ].each do |path|
        get path, headers: NATIVE

        assert_response :success
        assert_select "details[data-testid='app-profile-menu'][data-controller='profile-menu']",
                      count: 1, message: "#{path} is missing the profile menu"
        assert_select "[data-testid='app-streak'][aria-label='0 day streak']", text: "0",
                      count: 1, message: "#{path} is missing the zero streak"
        assert_select "a[href=?]", profile_path, count: 1
      end
    end

    # The header's `title:` decides its left-hand side and nothing else: a screen
    # that names itself gets its own <h1>, and only Home — which has no title,
    # because the brand is its title — falls back to the wordmark. Never both.
    test "the shared header shows the wordmark only where a screen has no title" do
      get app_home_path, headers: NATIVE
      assert_response :success
      assert_select "span", text: "langlets.", count: 1

      { app_library_path => "Library", new_app_import_request_path => "Add a video" }.each do |path, title|
        get path, headers: NATIVE

        assert_response :success
        assert_select "h1", text: title
        assert_select "span", text: "langlets.", count: 0,
                      message: "#{path} names itself; it should not also carry the wordmark"
      end
    end

    test "Home alone shows one review card per due language with distinct lesson token counts" do
      spanish_tokens = [
        [ "Hola", "Hello" ],
        [ "Amigo", "Friend" ],
        [ "Gracias", "Thanks" ]
      ].each_with_index.map do |(word, translation), index|
        phrase = create_translated_phrase!(
          medium: @medium, l1: @spanish, l2: @english,
          text_l1: word, text_l2: translation, timestamp: "00:00:0#{index + 1}"
        )
        create_translated_token!(
          phrase: phrase, l1_start_index: 0, l1_end_index: word.length - 1,
          index_type: :character_index, translation: translation
        )
      end
      @user.saved_phrase_tokens.concat(spanish_tokens)

      arabic = languages(:arabic)
      arabic_medium = Medium.create!(url: "https://www.youtube.com/watch?v=arabic12345", language: arabic)
      arabic_phrase = create_translated_phrase!(
        medium: arabic_medium, l1: arabic, l2: @english,
        text_l1: "مرحبا", text_l2: "Hello", timestamp: "00:00:01"
      )
      arabic_token = create_translated_token!(
        phrase: arabic_phrase, l1_start_index: 0, l1_end_index: 4,
        index_type: :character_index, translation: "Hello"
      )
      @user.saved_phrase_tokens << arabic_token

      spanish_review = ReviewLessonBuilder.new(@user, language_code: @spanish.iso_name).build!
      arabic_review = ReviewLessonBuilder.new(@user, language_code: arabic.iso_name).build!

      get app_home_path, headers: NATIVE
      assert_response :success
      assert_select "[data-testid='daily-vocab-review']", count: 1
      assert_select "[data-testid='daily-vocab-banner']", count: 2
      assert_select "a[href=?]", review_lessons_path(language_code: @spanish.iso_name), text: /Spanish.*3 words due/m
      assert_select "a[href=?]", review_lessons_path(language_code: arabic.iso_name), text: /Arabic.*1 word due/m
      assert_match "A few minutes today will help these words stick.", response.body

      [ app_library_path, new_app_import_request_path ].each do |path|
        get path, headers: NATIVE
        assert_response :success
        assert_select "[data-testid='daily-vocab-review']", count: 0
      end

      LessonUser.create!(user: @user, lesson: spanish_review)
      spanish_review.update!(review_build_status: :finished)

      get app_home_path, headers: NATIVE
      assert_response :success
      assert_select "[data-testid='daily-vocab-banner']", count: 2
      assert_select "[data-testid='daily-vocab-review']" do
        assert_select "a[href=?]", review_lessons_path(language_code: arabic.iso_name), text: /Arabic.*1 word due/m
        assert_select "a[href=?]", review_lessons_path(language_code: @spanish.iso_name), text: /Spanish.*✓.*Practice more/m
      end

      LessonUser.create!(user: @user, lesson: arabic_review)
      arabic_review.update!(review_build_status: :finished)

      get app_home_path, headers: NATIVE
      assert_response :success
      assert_select "[data-testid='daily-vocab-review']", count: 1
      assert_select "[data-testid='daily-vocab-banner']", count: 2
      assert_select "a[href=?]", review_lessons_path(language_code: @spanish.iso_name), text: /Spanish.*✓.*Practice more/m
      assert_select "a[href=?]", review_lessons_path(language_code: arabic.iso_name), text: /Arabic.*✓.*Practice more/m
    end

    test "the queue badge counts only active imports" do
      @user.import_requests.create!(youtube_url: @medium.url, youtube_video_id: "kJQP7kiw5Fk",
                                    clip_language: "Spanish", translation_language: "English",
                                    status: :importing, progress_percent: 68)
      @user.import_requests.create!(youtube_url: "https://www.youtube.com/watch?v=aaaaaaaaaaa",
                                    youtube_video_id: "aaaaaaaaaaa",
                                    clip_language: "Spanish", translation_language: "English",
                                    status: :ready)

      get "/app", headers: NATIVE

      assert_response :success
      assert_equal 1, controller.view_assigns["queue_badge_count"]
    end

    # Cancelling costs nothing and gives nothing back, because a queued import
    # has not been paid for yet — the credit moves when the course is published
    # into the user's channel, which a cancelled import never reaches.
    test "cancelling a queued import leaves the balance alone" do
      queued = @user.import_requests.create!(
        youtube_url: "https://www.youtube.com/watch?v=cancelaaaaa", youtube_video_id: "cancelaaaaa",
        clip_language: "Spanish", translation_language: "English", title: "Waiting",
        status: :queued
      )
      before = @user.reload.credit_balance

      delete app_import_request_path(queued), headers: NATIVE

      assert_redirected_to new_app_import_request_path
      assert queued.reload.canceled?
      assert_equal before, @user.reload.credit_balance
      assert_equal 0, @user.credit_ledger_entries.import_refund.count
    end

    test "an import that has already started cannot be cancelled" do
      importing = @user.import_requests.create!(
        youtube_url: "https://www.youtube.com/watch?v=runningaaaa", youtube_video_id: "runningaaaa",
        clip_language: "Spanish", translation_language: "English", title: "Running",
        status: :importing
      )

      delete app_import_request_path(importing), headers: NATIVE

      assert importing.reload.importing?
    end

    test "the Library derives language pills from visible courses and filters by them" do
      french = languages(:french)
      other_medium = Medium.create!(url: "https://www.youtube.com/watch?v=bbbbbbbbbbb",
                                    language: french)
      create_translated_course!(name: "Bonjour", slug: "bonjour-x", main_media_url: other_medium.url,
                     youtube_video_id: "bbbbbbbbbbb", language: french,
                     translation_language: @english, user: @user, status: :published)

      get app_library_path, headers: NATIVE

      assert_response :success
      assert_match "Despacito", response.body
      assert_match "Bonjour", response.body
      assert_select "turbo-frame#library-results"
      assert_select "a[href*='language=es'][data-turbo-frame='library-results']", text: /Spanish/
      assert_select "a[href*='language=fr'][data-turbo-frame='library-results']", text: /French/
      assert_select "form[data-turbo-frame='library-results']"

      get app_library_path(language: french.iso_name), headers: NATIVE

      assert_response :success
      assert_match "Bonjour", response.body
      assert_no_match "Despacito", response.body
      assert_select "a[aria-current=page]", text: /French/
    end

    test "the Library offers Playlists only when the user has one" do
      get app_library_path, headers: NATIVE
      assert_select "a", text: "Playlists", count: 0

      playlist = Playlist.create!(name: "Mobile Favorites", slug: "mobile-favorites", user: @user)
      playlist.courses << @course

      get app_library_path, headers: NATIVE
      assert_select "a[href*='filter=playlists']", text: "Playlists"

      get app_library_path(filter: "playlists"), headers: NATIVE
      assert_response :success
      assert_select "a[href=?][data-turbo-frame=_top]", playlist_path(playlist), text: /Mobile Favorites/
      assert_select ".grid.grid-cols-2", count: 0
    end

    # Course (and channel) cards live inside <turbo-frame id="library-results">.
    # Without data-turbo-frame="_top" a tap is captured by that frame, Turbo
    # fetches CoursesController#show looking for a matching #library-results
    # frame in the response, finds none, and the native app renders "Content
    # missing" instead of navigating to the course.
    test "the Library course cards break out of the results frame" do
      get app_library_path, headers: NATIVE

      assert_response :success
      assert_select "turbo-frame#library-results a[href=?][data-turbo-frame=_top]", course_path(@course)
      assert_select "turbo-frame#library-results a[href^='/channels/']", count: 0
      assert_no_match @user.default_channel.name, response.body
    end

    test "the Library search accepts a pasted link" do
      get "/app/library", params: { q: "https://youtu.be/kJQP7kiw5Fk" }, headers: NATIVE

      assert_response :success
      assert_match "Despacito", response.body
    end
  end
end
