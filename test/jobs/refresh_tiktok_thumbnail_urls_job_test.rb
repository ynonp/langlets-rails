require "test_helper"

class RefreshTiktokThumbnailUrlsJobTest < ActiveJob::TestCase
  ID = "6718335390845095173"
  URL = "https://www.tiktok.com/@scout2015/video/#{ID}"
  OLD_URL = "https://p16-sign-va.tiktokcdn.com/old?x-expires=1"

  setup do
    @user = User.create!(email: "thumbnail-refresh@example.com", password: "password123", confirmed_at: Time.zone.now)
  end

  test "stores an HTML cover and skips it on subsequent backfills" do
    course = create_course(URL)
    image = Tiktok::Cover::Image.new("image bytes", "image/jpeg", "jpg")
    fetch = lambda do |url, video_id:|
      assert_equal URL, url
      assert_equal ID, video_id
      image
    end

    Tiktok::Cover.stub(:fetch, fetch) do
      assert_equal({ stored: 1 }, RefreshTiktokThumbnailUrlsJob.perform_now)
    end
    course.reload
    assert_equal image.bytes, course.tiktok_cover.download
    assert_match %r{/rails/active_storage/blobs/proxy/}, course.thumbnail_url
    Tiktok::Cover.stub(:fetch, ->(*) { flunk "Stored covers must not be fetched again" }) do
      assert_equal({ skipped: 1 }, RefreshTiktokThumbnailUrlsJob.perform_now)
    end
  end

  test "keeps the previous URL on failure and continues with later courses" do
    failed = create_course(URL)
    next_course = create_course("https://www.tiktok.com/@another/video/7234567890123456789")
    fetch = lambda do |url, video_id:|
      raise Tiktok::Cover::Unavailable, "no cover" if url == URL

      Tiktok::Cover::Image.new("image bytes", "image/jpeg", "jpg")
    end

    Tiktok::Cover.stub(:fetch, fetch) do
      assert_equal({ failed: 1, stored: 1 }, RefreshTiktokThumbnailUrlsJob.perform_now)
    end
    assert_equal OLD_URL, failed.reload.thumbnail_url
    assert next_course.reload.tiktok_cover.attached?
  end

  test "does not fetch or change YouTube thumbnails" do
    course = create_course("https://www.youtube.com/watch?v=dQw4w9WgXcQ")
    Tiktok::Cover.stub(:fetch, ->(*) { flunk "YouTube must not be fetched" }) do
      RefreshTiktokThumbnailUrlsJob.perform_now(course.id)
    end
    assert_equal OLD_URL, course.reload.thumbnail_url
  end

  private

  def create_course(url)
    Course.create!(name: "Cover", slug: "cover-#{SecureRandom.hex(4)}",
      main_media_url: url, thumbnail_url: OLD_URL, user: @user)
  end
end
