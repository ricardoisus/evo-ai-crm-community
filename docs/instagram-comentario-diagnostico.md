# Instagram: comentário "venda/vendas" → diagnóstico pelo Direct (Social Selling)

Fluxo aprovado por Ricardo em 10/12/2026 para a caixa **inconvendas**. **DESLIGADO por padrão.**
Ligar com `social_selling_settings.config.comment_trigger_enabled = true`, pela API do Social Selling ou por job Rails.
O endpoint exige a assinatura X-Hub-Signature-256 validada com `INSTAGRAM_APP_SECRET` para comentários e toques do diagnóstico.
O motor de comentários da AMH continua intocado. Daqui só vieram as peças: casamento da palavra, transporte `recipient.comment_id` e idempotência por comentário.

## Peças
| Peça | Arquivo |
|---|---|
| Entrada do webhook (`entry.changes`, field `comments`) | `Webhooks::InstagramEventsJob` → `SocialSelling::CommentTrigger.ingest` |
| Registro e idempotência por comentário | `SocialSellingCommentEvent`, índice único `inbox_id + comment_id` (migração `20261210233000`) |
| Resposta privada com botão postback + resposta pública sorteada | `SocialSelling::CommentReplyJob` → `CommentTrigger#reply!` |
| Toque no botão (`ssdiag:<evento>`) → convite (saída) + toque (entrada) na conversa, modo diagnóstico | `CommentTrigger.postback` / `#start!`, `SocialSelling::Diagnostic.start!` |
| Marcação do agente `[opções: a \| b]` → `quick_replies`; `[imagem: chave]` → anexo local (`public/social_selling/diagnostico/`) | `SocialSelling::Diagnostic.parse`, `AgentBots::MessageCreator`, `Instagram::BaseSendService#message_params` |
| Lembrete único após `diagnostic_reminder_hours` (2 h), dentro da janela de 24 h | `Diagnostic.after_bot_reply` (do `AgentBots::PacedReplyJob`) → `SocialSelling::DiagnosticReminderJob` |
| Lead no formato do Form2026_017, origem `Form2026_021--Comentario_Vendas_Instagram` | `SocialSelling::LeadHandoff#lead_payload` + `Diagnostic.lead_extras` |

## Regras do gatilho
- **Casamento:** palavra inteira, sem diferenciar maiúscula/minúscula ou acento (`comment_keywords`, padrão `venda`, `vendas`).
- **Ignorados:**
  - a própria conta, as `exclude_usernames` e a conta/caixa reservada da AMH;
  - o mesmo perfil de novo (já respondido, incerto ou iniciado);
  - prospect em `conversa_existente`/`abordado`/`respondeu`, ou com conversa lida do Direct;
  - contato com mensagens na caixa, ou com `social_lead`;
  - comentário com mais de 7 dias (a partir do timestamp do webhook).
- A reserva do convite compartilha a trava da configuração da caixa com a abertura do Social Selling. Um convite em andamento impede a abertura simultânea; quando enviado ou incerto, o prospect sai da fila de aberturas.
- **Uma resposta privada só:** resultado incerto (5xx ou erro de transporte) não é repetido.
- **Resposta pública:** só depois de a privada ser aceita.
- **Botão:** o Instagram limita o rótulo a 20 caracteres. Por isso o padrão é "Liberar diagnóstico" (`comment_button_title`).

O cadastro do diagnóstico exige WhatsApp e respostas canônicas às perguntas daquele caminho. E-mail continua opcional e preserva a espera de cinco minutos. A publicação e o comentário seguem em `comentario`; o n8n usa `form_name` para preencher `form_name_1`.

## Configuração (`social_selling_settings.config`)
`comment_trigger_enabled` (false), `comment_keywords`, `comment_public_reply_enabled` (true), `comment_public_replies`,
`comment_private_reply` (`{nome}` vira ", Ana" ou some), `comment_button_title`, `diagnostic_reminder_hours` (2),
`diagnostic_reminder_text`.

## Correção junto
Antes desta mudança, todo comentário real que chegava em `entry.changes` ia para `Instagram::TestEventService` e quebrava o job com `NoMethodError`.
Agora o evento de teste da Meta só é tratado quando traz `sender`/`recipient`.

## Resposta ao Story (13/12/2026, DESLIGADO por padrão)
`SocialSelling::StoryTrigger`, chamado pelo `SocialSellingListener` antes do agente. Quando a **primeira** mensagem da pessoa responde a um
Story/anúncio no Story (`content_attributes` com `story_id`/`story_url`) e casa a palavra, a conversa entra em modo diagnóstico igual à do
comentário (sem resposta privada nem botão: a resposta ao Story já abre a janela de 24 h). Quem já tinha conversa ou triagem **recomeça** (decisão de Ricardo, 14/12/2026); ficam de fora lead já cadastrado, IA desativada e diagnóstico com menos de 24 h. Ligar com `config.story_trigger_enabled = true` (desligar impede novos; os iniciados e seus lembretes seguem pelo estado gravado; no teste, preencher também `lead_test_usernames`);
usa `comment_keywords`, `comment_only_usernames` e `exclude_usernames`. Registro em `social_selling_comment_events` (`story:<id da mensagem>`).
Detalhes e prompt: `Incon/implementacao/instagram/story-vendas-diagnostico-2026-12-13.md`.
