# Tracking nativo do WhatsApp na CRA

## Escopo

A primeira operação usa exclusivamente a caixa WhatsApp anexada à instância CRA. Use a regra ativa com escopo `client:cra` e etapa `Pré-Qualificado`. A configuração inicial publica regras para `Lead` no dataset web, `LeadSubmitted` no dataset de mensagens e `QualifiedLead` no dataset da origem selecionada.

As mensagens ao vivo da caixa anexada ficam gravadas como `imported`; o tracking as reconhece pela marca de observação e continua ignorando históricos. Os sinais de origem dependem da captura de aquisição já existente: `CRA_ACQUISITION_ENABLED=true` no Sidekiq e a regra ativa `client:cra` da caixa.

Credencial Meta recusada (expirada ou sem permissão) deixa a conversão em `configuration_error`, com nova tentativa manual dentro dos sete dias; limites de uso são repetidos. A leitura de anúncios segue tentando com espera quando o token de leitura é recusado ou o anúncio não está visível.

A tela e a API atendem somente a caixa anexada à instância CRA. A publicação recusa combinações que nunca disparariam (origem, evento e dataset incompatíveis). O histórico registra ID do evento, origem, regra, etapa e horário do evento.

`QualifiedLead` usa a primeira prova disponível do contato: o enriquecimento aplicado da aquisição, o sinal da própria aquisição ou o das mensagens recebidas, nesta ordem. Os recibos importados do legado impedem novo envio do mesmo contato.

Passados os sete dias, nenhuma entrega é enviada e todas perdem os dados pessoais, mantendo a identidade de deduplicação. Estado do site, eventos e recibos de entrada seguem os prazos do sistema anterior. Números que não contam como lead vão em `WHATSAPP_TRACKING_CRA_IGNORED_PHONES` (separados por vírgula, no web e no Sidekiq, fora de arquivos versionados).

A atribuição web usa o marcador existente e o consentimento vigente. O clique CTWA usa o identificador entregue pelo provedor em `ctwaClid`; `ctwaPayload` e `conversionData` não são identificadores de clique. O módulo usa a mesma chave de deduplicação e o mesmo cálculo do ID da conversão que o legado. A configuração por caixa tem rascunho e publicação independentes. Os recibos mostram resultado e códigos numéricos da Meta.

## Enriquecimento dos cards

O card é preenchido pelo próprio CRM, sem enriquecimento enviado de fora:

- ID, link e título do anúncio seguem as regras do legado: aceitam também `source_id`, `source_url` e `source_type`; o ID é numérico; o link só vale em HTTPS para fb.me, facebook.com e instagram.com, guardado sem query nem fragmento; título e nomes vão até 255 caracteres, não bytes.
- Em referência de anúncio, dispositivo, app do clique, segundos do clique à mensagem e formato do anúncio entram já na criação do card, antes da resolução, e permanecem nas projeções seguintes.
- A resolução do anúncio é consultada de novo a cada 24 horas. O anúncio continua resolvido enquanto isso e, se a consulta falhar, mantém os últimos nomes. Quando algo muda, os cards ligados ao anúncio são projetados outra vez.
- Um clique CTWA que também traz o marcador da jornada do site recebe somente as UTMs dessa jornada, enquanto houver consentimento de publicidade, na criação do card e na projeção do anúncio.
- A projeção da resolução nos cards só roda para a caixa em produção. `cra_acquisition_id` de card novo é o ID da aquisição nativa; card já enriquecido pelo legado mantém o ID que tinha.

## Preparação e observação

1. Conclua a revisão dos PRs Rails e frontend. Publique as imagens das revisões integradas e aplique as migrations do Rails pelo fluxo da Stack Portainer. Suba web e Sidekiq com a mesma revisão.
2. Configure as referências com os valores existentes do cofre. Use `WHATSAPP_TRACKING_CRA_DEDUP_SECRET` para a chave de deduplicação da CRA, `WHATSAPP_TRACKING_CRA_SITE_TOKEN` para o cabeçalho da borda, `WHATSAPP_TRACKING_META_CRA_SITE_TOKEN` para o dataset do site, `WHATSAPP_TRACKING_META_CRA_MESSAGING_TOKEN` para o dataset de mensagens e `WHATSAPP_TRACKING_CRA_AD_READ_TOKEN` para a leitura da conta de anúncios. Mantenha os valores fora de arquivos versionados.
3. Execute `whatsapp_tracking:configure_cra` com `WHATSAPP_TRACKING_CRA_INBOX_ID`. O comando ensaia a configuração numa transação revertida. Execute novamente com `WHATSAPP_TRACKING_COMMIT_CONFIGURATION=true` para aplicar. Defina `WHATSAPP_TRACKING_OBSERVE_INBOX_IDS` somente com o ID da caixa CRA.
4. Carregue o estado do site pelo importador com o exportador em [cra-website.sql](whatsapp-tracking/cra-website.sql). Habilite o endpoint `POST /webhook/cra-whatsapp-site-v1` com `WHATSAPP_TRACKING_CRA_SITE_ENABLED=true` e `WHATSAPP_TRACKING_CRA_SITE_MODE=observe` para espelhar eventos e revogações. A entrada CRM espelhada pode ser validada sem criar contatos ou cards.
5. Compare o histórico `observation` com a operação n8n da CRA por ID de evento, origem, nome, dataset, horário e estágio. Compare também resolução de anúncios, regras de consentimento e dados exibidos no card. Teste CAPI com um evento sintético e código de Test Events. Registre os casos de tráfego real que ainda não chegaram. Mantenha o n8n como único emissor durante a observação.

## Virada

A virada tira o n8n do caminho do tracking inteiro: captura, atribuição, envio à Meta, entrada do site, resolução de anúncios e enriquecimento dos cards. Em cada momento há um único emissor.

Antes de começar, reproduza o histórico sem entrega (transações revertidas, HTTP e filas bloqueados) e compare com o legado a extração dos sinais, os envios aceitos e os dados dos cards. Explique cada divergência. O serviço web precisa estar com healthcheck implantado antes de receber a borda do site.

1. Verifique profundidade e consumidores das filas dedicadas `cra.site.ingest` e `cra.messages.upsert`, além do estado de `cra.meta_outbox`, `cra.crm_outbox`, `cra.inbound` e `cra.ad_cache`. Identifique pendências elegíveis e preserve as filas e as tabelas existentes. Faça backup dos fluxos e dos estados de controle.
2. Capture os recibos e o estado do site em transações somente leitura. Rode os importadores em ensaio. Confira que entregas aceitas, entregas incertas e leases abertos aparecem nas contagens. Leases do legado importados ficam incertos. Não repita uma entrega incerta apenas por ausência no painel Meta.
3. Drene `cra.crm_outbox` até não restar item pendente, em nova tentativa ou com lease. Então feche as travas do legado: `meta_enabled`, `crm_enabled` e `resolver_enabled` em `false`.
4. Alterne o destino da borda para o Evo. Trate separadamente a fila do site, o consumidor das mensagens e os cronogramas, e desative um consumidor somente depois de drenar ou reconciliar o que ele tem.
5. Atualize os snapshots após a última rodada do legado, então aplique `whatsapp_tracking:import_cra_website` e `whatsapp_tracking:import_cra_meta_receipts` com `WHATSAPP_TRACKING_COMMIT_WEBSITE=true` e `WHATSAPP_TRACKING_COMMIT_RECEIPTS=true`, respectivamente. Envie os JSON pelo stdin com permissão restrita. Informe a caixa CRA ao importador de recibos. Compare as contagens com o exportador e descarte os arquivos temporários.
6. Defina `WHATSAPP_TRACKING_CRA_SITE_RULE_ID` com a regra ativa da caixa e altere `WHATSAPP_TRACKING_CRA_SITE_MODE` para `native`. Com o n8n da CRA sem emitir, autorize somente a caixa CRA em `WHATSAPP_TRACKING_DELIVERY_INBOX_IDS` e `WHATSAPP_TRACKING_CRA_PRODUCTION_OWNER_INBOX_ID`, então defina `WHATSAPP_TRACKING_DELIVERY_ENABLED=true`. A partir daí as resoluções ligadas durante a observação também são projetadas nos cards.
7. Acompanhe a profundidade e os recibos do Evo, a saúde do web e do Sidekiq, o isolamento da Vetorial e o primeiro lead de cada origem. Confira em um card novo de anúncio a campanha, o dispositivo, o app, o atraso e o formato preenchidos pelo Evo. Examine divergências com o mesmo ID antes de reprocessar.
8. Conferidos os envios e a entrada do site, desative os fluxos do resolvedor de anúncios, da entrada do site e da fila do site (com a fila vazia e a borda no Evo) e os emissores CAPI e `QualifiedLead` do fluxo de ingestão. Não espere a janela de sete dias do legado.
9. O consumidor das mensagens fica apenas como sombra até haver tráfego real conferido. Depois, desligue primeiro a publicação RabbitMQ da instância CRA na Evolution, deixe a fila esvaziar e então desative o consumidor. Permanece somente a manutenção, que aplica a retenção ao arquivo legado.

Sem tráfego no momento da virada, registre que ela foi executada e que a entrega não foi verificada.

## Reversão

Retire o proprietário de produção do Evo antes de restaurar emissores legados. Reconcilie recibos aceitos e tentativas incertas do Evo por ID na trilha do legado antes de permitir novo envio. Volte o endpoint da borda e os consumidores CRA somente após comprovar que o Evo terminou ou reteve os trabalhos em voo: reative os fluxos pelo backup, restaure `crm_enabled`, `resolver_enabled` e `meta_enabled` e religue a publicação RabbitMQ da instância. O legado não qualifica cards que receberam o ID de aquisição nativo; registre quais são. Preserve bancos, versões, filas e históricos para a retomada.

## Dados de correspondência na Meta

As entregas nativas da CRA usam o ID do contato do Evo com HMAC em `external_id`. Conversões com jornada identificada também preservam o ID de visitante que já era enviado. E-mail, nome e sobrenome disponíveis no cadastro são normalizados e enviados com SHA-256.

Nas conversões de site com consentimento de anúncios, o Evo consulta o IP do evento de navegador na base local GeoLite2 City e inclui cidade, estado, país e CEP quando a base retorna esses dados. O caminho local é `vendor/db/GeoLiteCity.mmdb`. A configuração existente `IP_LOOKUP_API_KEY` baixa a base no bootstrap se ela estiver ausente. Verifique a disponibilidade da base nos processos web e Sidekiq antes de validar o enriquecimento em produção. Se a consulta falhar ou a base estiver ausente, a conversão segue com os campos disponíveis. O clique direto para WhatsApp fornece `ctwa_clid` e chega sem IP de navegador.
