module App
  # The Feed tab: the user's own Langlets library replayed as a vertical,
  # full-screen video feed, in random order. It exists so learners re-meet
  # everything they've already imported or added — watching a video again with
  # its subtitles is cheap revision, and each slide links straight to practice.
  #
  # "The user's library" is exactly two sets: courses their ready imports
  # produced and courses they added (Enrollment, from any source). Community
  # Library content they never added stays out — the feed is for recall, not
  # discovery. Readability is re-checked here because an Enrollment survives
  # its Channel going private.
  #
  # The page renders only lightweight slide metadata. Subtitles are fetched per
  # course by the feed controller as a slide approaches the viewport, so a large
  # library doesn't turn the first render into one giant transcript query.
  class FeedController < BaseController
    LIMIT = 150
    PAGE_SIZE = 5

    def show
      load_batch(shuffled_course_ids)
    end

    def page
      cursor = Rails.application.message_verifier(:feed_page).verified(params[:cursor].to_s, purpose: current_user.id.to_s)
      return head :not_found unless cursor

      load_batch(cursor)
      response.headers["Cache-Control"] = "private, no-store"
      render json: {
        html: render_to_string(partial: "cards", formats: [:html]),
        next_url: @next_url
      }
    end

    def subtitles
      course = library_courses.find_by!(slug: params[:course_slug])
      lesson = course.lessons.where.not(medium_id: nil).order(:order).first
      raise ActiveRecord::RecordNotFound unless lesson

      phrases = Phrase.where(medium_id: lesson.medium_id)
                      .includes(:l1, :phrase_tokens, phrase_translations: :language, localized_translation: :language)
                      .to_a

      # The browser cache would otherwise keep a stale shape after a deploy
      # and the feed is cheap to refetch.
      response.headers["Cache-Control"] = "private, no-store"
      render json: Feed::Subtitles.new(phrases).as_json
    end

    private

    def load_batch(ids)
      @courses = []
      first_lessons = {}
      # A course may have been removed or made private after the cursor was issued.
      while @courses.empty? && ids.any?
        batch_ids = ids.first(PAGE_SIZE)
        ids = ids.drop(PAGE_SIZE)
        @courses = library_courses.where(id: batch_ids).includes(:language, :course_translations).in_order_of(:id, batch_ids).to_a
        first_lessons = first_lesson_by_course(@courses.map(&:id))
        @courses.select! { |course| first_lessons.key?(course.id) && course.video_id.present? }
      end

      return if @courses.empty?

      @next_lessons = next_lesson_by_course(@courses.map(&:id), first_lessons)
      ids = shuffled_course_ids(after: @courses.last.id) if ids.empty?
      if ids.any?
        cursor = Rails.application.message_verifier(:feed_page).generate(ids, purpose: current_user.id.to_s)
        @next_url = app_feed_page_path(cursor: cursor, format: :json)
      end
    end

    def shuffled_course_ids(after: nil)
      playable = Lesson.where.not(medium_id: nil).select(:course_id)
      ids = library_courses.where(id: playable).order(:id).limit(LIMIT)
                           .pluck(:id, :youtube_video_id, :main_media_url)
                           .filter_map { |id, video_id, url| id if video_id.present? || VideoSource.video_id(url).present? }
                           .shuffle
      ids.rotate! if ids.size > 1 && ids.first == after
      ids
    end

    # Each condition is its own `where(id: subquery)`. Combining them with
    # `merge` would not AND them: merge replaces an earlier condition on the
    # same column, and the feed would quietly become every visible course.
    def library_courses
      own = Course.where(id: current_user.ready_imported_course_ids)
                  .or(Course.where(id: current_user.enrollments.select(:course_id)))

      Course.published
            .where(id: own.select(:id))
            .where(id: ChannelContentQuery.courses_visible_to(current_user).select(:id))
    end

    # Lessons route by slug, so the slug is selected alongside the ids.
    def first_lesson_by_course(course_ids)
      Lesson.where(course_id: course_ids)
            .where.not(medium_id: nil)
            .order(:course_id, :order)
            .select("DISTINCT ON (lessons.course_id) lessons.id, lessons.course_id, lessons.slug")
            .index_by(&:course_id)
    end

    # Practice resumes at the first lesson the user hasn't finished, which is
    # what the course page offers too. A completed course starts over.
    def next_lesson_by_course(course_ids, first_lessons)
      completed = current_user.lesson_users.joins(:lesson)
                              .where(lessons: { course_id: course_ids })
                              .select(:lesson_id)
      unfinished = Lesson.where(course_id: course_ids)
                         .where.not(id: completed)
                         .order(:course_id, :order)
                         .select("DISTINCT ON (lessons.course_id) lessons.id, lessons.course_id, lessons.slug")
                         .index_by(&:course_id)

      first_lessons.merge(unfinished)
    end
  end
end
