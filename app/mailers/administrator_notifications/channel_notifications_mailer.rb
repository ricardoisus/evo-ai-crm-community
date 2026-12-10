class AdministratorNotifications::ChannelNotificationsMailer < AdministratorNotifications::BaseMailer
  def facebook_disconnect(inbox)
    subject = 'Your Facebook page connection has expired'
    send_notification(subject, action_url: inbox_url(inbox))
  end

  def instagram_disconnect(inbox)
    subject = 'Your Instagram connection has expired'
    send_notification(subject, action_url: inbox_url(inbox))
  end

  def whatsapp_disconnect(inbox)
    subject = 'Your Whatsapp connection has expired'
    send_notification(subject, action_url: inbox_url(inbox))
  end

  def email_disconnect(inbox)
    subject = 'Your email inbox has been disconnected. Please update the credentials for SMTP/IMAP'
    send_notification(subject, action_url: inbox_url(inbox))
  end

  # Social Selling: o navegador do homelab (instagram-gateway) parou por bloqueio do Instagram (423). Só as aberturas
  # pelo navegador ficam pausadas; a tela /social-selling mostra o motivo e o botão "Entrar na conta".
  def social_selling_browser_blocked(inbox, motivo, emails = nil)
    subject = "Social Selling (#{inbox.name}): o Instagram pediu atenção no navegador"
    send_notification(subject, to: emails, action_url: "#{ENV.fetch('FRONTEND_URL', nil)}/social-selling",
                               meta: { 'motivo' => motivo, 'inbox_name' => inbox.name })
  end
end
