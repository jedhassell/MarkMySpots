class MapMailer < ApplicationMailer
  def map_created(map, recipient_email)
    @map = map
    @map_url = map_url(@map.slug)
    @manage_key_url = manage_map_key_url(@map.slug, token: @map.generate_token_for(:manage_edit_key))

    mail(
      to: recipient_email,
      subject: %(Your map "#{@map.title}" is live on Mark My Spots)
    )
  end
end
