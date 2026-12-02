class RefreshTiktokThumbnailUrlsJob < ApplicationJob
  queue_as :default

  retry_on Tiktok::Cover::Unavailable, wait: :polynomially_longer, attempts: 4

  def perform(course_id = nil)
    return store_cover(Course.find_by(id: course_id)) if course_id

    counts = Hash.new(0)
    Course.where("main_media_url ILIKE ?", "%tiktok.com/%").find_each do |course|
      counts[store_cover(course)] += 1
    rescue StandardError => error
      counts[:failed] += 1
      Rails.logger.warn "TikTok cover backfill failed for course #{course.id}: #{error.message}"
    end
    Rails.logger.info "TikTok cover backfill: #{counts.inspect}"
    counts
  end

  private

  def store_cover(course)
    return :skipped unless course&.tiktok?
    return :skipped if course.tiktok_cover.attached?

    source = course.main_media_url
    image = Tiktok::Cover.fetch(source, video_id: course.video_id)
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new(image.bytes), filename: "tiktok-cover.#{image.extension}",
      content_type: image.content_type, identify: false
    )

    course.with_lock do
      return :skipped if course.main_media_url != source || course.tiktok_cover.attached?

      ActiveStorage::Attachment.create!(record: course, name: "tiktok_cover", blob: blob)
      path = Rails.application.routes.url_helpers.rails_storage_proxy_path(blob)
      host = Rails.application.config.action_mailer.default_url_options[:host] if Rails.env.production?
      course.update_column(:thumbnail_url, host ? "https://#{host}#{path}" : path)
    end
    :stored
  ensure
    blob.purge if blob&.persisted? && !blob.attachments.exists?
  end
end
