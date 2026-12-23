class MapMailer < ApplicationMailer
  def map_created(map, recipient_email)
    @map = map
    @map_url = map_url(@map.slug)
    @add_key_url = if @map.open_for_editing?
      add_map_key_url(@map.slug, token: @map.generate_token_for(:add_edit_key))
    end

    mail(
      to: recipient_email,
      subject: %(Your map "#{@map.title}" is live on Mark My Spots)
    )
  end
end
