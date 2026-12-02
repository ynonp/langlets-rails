require "test_helper"

class TiktokCoverTest < ActiveSupport::TestCase
  ID = "6718335390845095173"
  URL = "https://www.tiktok.com/@scout2015/video/#{ID}"
  COVER = "https://p16-sign-va.tiktokcdn.com/cover.jpg"
  ORIGINAL = "https://p16-sign-va.tiktokcdn.com/original.jpg"
  JPEG_HEADER = "\xFF\xD8\xFF\xE0\x00\x10JFIF\x00".b

  test "matches the post and falls back to the original when the static cover fails" do
    fetcher = Tiktok::Cover.new
    get = lambda do |url, **_options|
      case url
      when URL then [ page(ID), "text/html" ]
      when COVER then raise Tiktok::Cover::Unavailable, "expired"
      when ORIGINAL then [ JPEG_HEADER, "image/jpeg" ]
      else flunk "Unexpected URL"
      end
    end

    image = fetcher.stub(:get, get) { fetcher.fetch(URL, video_id: ID) }
    assert_equal JPEG_HEADER, image.bytes
    assert_equal "jpg", image.extension
  end

  test "rejects a page for a different post before requesting any image" do
    fetcher = Tiktok::Cover.new
    get = lambda do |url, **_options|
      assert_equal URL, url
      [ page("9999999999999999999"), "text/html" ]
    end

    assert_raises(Tiktok::Cover::Unavailable) do
      fetcher.stub(:get, get) { fetcher.fetch(URL, video_id: ID) }
    end
  end

  private

  def page(id)
    item = { id: id, video: { cover: COVER, originCover: ORIGINAL } }
    state = { "__DEFAULT_SCOPE__" => { "webapp.video-detail" => { itemInfo: { itemStruct: item } } } }
    %(<script id="__UNIVERSAL_DATA_FOR_REHYDRATION__" type="application/json">#{state.to_json}</script>)
  end
end
