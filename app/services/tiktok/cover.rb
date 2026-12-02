require "net/http"
require "json"

module Tiktok
  class Cover
    class Unavailable < StandardError; end

    TYPES = { "image/jpeg" => "jpg", "image/png" => "png", "image/webp" => "webp" }.freeze
    CDN_SUFFIXES = %w[tiktokcdn.com tiktokcdn-us.com tiktokcdn-eu.com].freeze
    PAGE_LIMIT = 5.megabytes
    IMAGE_LIMIT = 4.megabytes
    Image = Data.define(:bytes, :content_type, :extension)

    def self.fetch(url, video_id:)
      new.fetch(url, video_id: video_id.to_s)
    end

    def fetch(url, video_id:)
      page_url = Url.canonical(url)
      if Url.video_id(page_url).blank?
        video = VideoSource.fetch(url)
        page_url = video.canonical_url if video.tiktok?
        video_id = video.video_id.to_s if video_id.blank?
      end
      unless video_id.present? && Url.video_id(page_url) == video_id
        raise Unavailable, "TikTok page URL does not match the video"
      end

      html, = get(page_url, limit: PAGE_LIMIT, accept: "text/html") { |host| host == "www.tiktok.com" }
      document = Nokogiri::HTML(html)
      state = document.at_css("script#__UNIVERSAL_DATA_FOR_REHYDRATION__")
      item = JSON.parse(state&.content.to_s).dig("__DEFAULT_SCOPE__", "webapp.video-detail", "itemInfo", "itemStruct")
      raise Unavailable, "TikTok page did not return the requested video" unless item&.fetch("id", nil).to_s == video_id

      video = item.fetch("video", {})
      candidates = [ video["cover"], video["originCover"], document.at_css('meta[property="og:image"]')&.[]("content"), video["dynamicCover"] ]
      candidates.compact.uniq.each do |candidate|
        image = download(candidate)
        return image if image
      end
      raise Unavailable, "TikTok page did not yield a downloadable cover"
    rescue JSON::ParserError
      raise Unavailable, "TikTok page did not contain video metadata"
    end

    private

    def download(url)
      bytes, type = get(url, limit: IMAGE_LIMIT, accept: "image/*") do |host|
        CDN_SUFFIXES.any? { |suffix| host == suffix || host.end_with?(".#{suffix}") }
      end
      detected_type = Marcel::MimeType.for(StringIO.new(bytes))
      Image.new(bytes, type, TYPES.fetch(type)) if TYPES.key?(type) && detected_type == type
    rescue Unavailable
      nil
    end

    def get(url, limit:, accept:, redirects: 2, &allowed_host)
      uri = URI.parse(url.to_s)
      unless uri.is_a?(URI::HTTPS) && uri.hostname && uri.port == 443 && !uri.userinfo && allowed_host.call(uri.hostname.downcase)
        raise Unavailable, "Unexpected TikTok response host"
      end

      body = +"".b
      type = nil
      location = nil
      Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 8) do |http|
        http.max_retries = 0
        http.request(Net::HTTP::Get.new(uri, { "User-Agent" => "Mozilla/5.0", "Accept" => accept })) do |response|
          case response
          when Net::HTTPSuccess
            type = response["Content-Type"].to_s.split(";").first
            response.read_body do |chunk|
              raise Unavailable, "TikTok response exceeded the size limit" if body.bytesize + chunk.bytesize > limit

              body << chunk
            end
          when Net::HTTPRedirection
            location = response["Location"]
            raise Unavailable, "Invalid TikTok redirect" if location.blank? || redirects.zero?
          else
            raise Unavailable, "TikTok returned HTTP #{response.code}"
          end
        end
      end
      return get(URI.join(uri, location).to_s, limit: limit, accept: accept, redirects: redirects - 1, &allowed_host) if location

      [ body, type ]
    rescue URI::Error, IOError, SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError => error
      raise Unavailable, "TikTok request failed (#{error.class})"
    end
  end
end
