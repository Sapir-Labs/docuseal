# frozen_string_literal: true

# Sapir fork: lets the signing pages be shown in a frame by the sites listed in
# EMBED_FRAME_ANCESTORS (space or comma separated origins, e.g. "https://koute.sapirlabs.com")
# and exposes the parsed allow-list to the form layout for origin-restricted postMessage hooks.
# Unset, nothing changes and the pages keep refusing to be framed.
module FrameableForm
  extend ActiveSupport::Concern

  included do
    after_action :allow_listed_frame_ancestors
    helper_method :embed_frame_ancestors
  end

  private

  def embed_frame_ancestors
    @embed_frame_ancestors ||= ENV['EMBED_FRAME_ANCESTORS'].to_s.split(/[\s,]+/).compact_blank
  end

  def allow_listed_frame_ancestors
    origins = embed_frame_ancestors
    return if origins.empty?

    response.headers.delete('X-Frame-Options')
    request.content_security_policy&.frame_ancestors(:self, *origins)
  end
end
