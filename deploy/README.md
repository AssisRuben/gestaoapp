# Hospedagem (gestaopec.com.br via Coolify)

> Este documento descrevia antes uma hospedagem self-hosted no PC via
> Cloudflare Tunnel + NSSM (`GestaoAppNext`/`GestaoAppCloudflared`). Essa
> configuração foi abandonada — os dois serviços do Windows continuam
> registrados na máquina, mas **desabilitados**, e não servem tráfego real há
> tempo. Os arquivos antigos (`setup-windows-services.ps1`,
> `cloudflared-config.yml`, `nssm.exe`) ficam aqui só como histórico.

## Onde roda

**Coolify** na VPS nova (desde dezembro de 2026; antes, Easypanel em outra VPS), rodando a imagem
`ghcr.io/assisruben/gestaoapp:latest`, atrás do Cloudflare. Banco, login e fotos no Supabase.

A VPS antiga do Easypanel tem que ficar DESLIGADA (ou o app parado): o site dentro dela também tem a
fila do WhatsApp e atenderia as conversas junto com o Coolify (é o mesmo banco).

## Deploy por imagem (desde 08/12/2026)

O site vira uma imagem Docker montada no GitHub, não na VPS:

1. Push no `main` → a **Verificação** (`.github/workflows/verificacao.yml`:
   lint, tipos, testes, build) roda.
2. Passou → a **Imagem Docker** (`.github/workflows/imagem.yml`) monta o
   `Dockerfile` e publica `ghcr.io/assisruben/gestaoapp:latest` e
   `ghcr.io/assisruben/gestaoapp:<commit>`. Commit com ✗ nunca vira imagem.
3. Com o webhook configurado (abaixo), o mesmo workflow manda o Coolify
   implantar e espera `https://gestaopec.com.br/api/saude?vivo=1` responder com
   o commit novo (até 15 min); sem o webhook, implantar é um clique em
   **Redeploy** no Coolify.

A service role e as outras chaves **não entram na imagem**: só as
`NEXT_PUBLIC_*` (que o Next grava no código do navegador e são públicas de
qualquer jeito). Antes, o Nixpacks gravava a service role nas camadas da imagem.

### Configurar (uma vez)

1. **GitHub** → repositório → Settings → Secrets and variables → Actions → New
   repository secret: `NEXT_PUBLIC_SUPABASE_URL` e
   `NEXT_PUBLIC_SUPABASE_ANON_KEY` (os mesmos valores de hoje).
2. Actions → **Imagem Docker** → Run workflow (a primeira imagem). Ou faça um
   push no `main`.
3. **Pacote da imagem**: GitHub → seu perfil → Packages → `gestaoapp` →
   Package settings → Change visibility → **Public** (a imagem não tem segredo;
   o código já é público). Se preferir privada: crie um token com
   `read:packages` e cadastre no Coolify (Keys & Tokens / registro do Docker).
4. **Coolify** → app do site:
   - Tipo **Docker Image** = `ghcr.io/assisruben/gestaoapp:latest`.
   - Environment Variables (na hora de subir, não no build): `NEXT_PUBLIC_SUPABASE_URL`,
     `NEXT_PUBLIC_SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `OPENAI_API_KEY` e as do
     WhatsApp (`EVOLUTION_URL`, `EVOLUTION_APIKEY`, `EVOLUTION_INSTANCIA`, `WHATSAPP_WEBHOOK_TOKEN`,
     `BOT_LIGADO`, `BOT_SO_TELEFONES` — ver `deploy/PLANO_AGENTE_SITE.md`).
   - Porta exposta **3000**; domínio `gestaopec.com.br`.
   - Deploy. Conferir: `https://gestaopec.com.br/api/saude` deve responder
     `{"ok":true,"versao":"<commit>"...}`.
5. **Deploy automático** (opcional):
   - Coolify → **Keys & Tokens** → API Tokens → crie um token com permissão **deploy** → GitHub
     secret `COOLIFY_TOKEN`.
   - Coolify → app → **Webhooks** → copie o *Deploy Webhook* (`https://<coolify>/api/v1/deploy?uuid=...`)
     → GitHub secret `COOLIFY_WEBHOOK`.
   - Apague o secret antigo `EASYPANEL_DEPLOY_URL`.
   - O workflow chama o webhook com **POST** (desde o Coolify 4.7 o GET devolve 405).

### Deploy pelo computador (sem esperar o GitHub)

`.env.coolify` (ignorado pelo git) com `COOLIFY_URL` e `COOLIFY_TOKEN` (permissões deploy + read).
App `gestaopec` = uuid `umxfwszg0n2smdgi06pumv2q`. Disparar: `POST {COOLIFY_URL}/api/v1/deploy?uuid=<uuid>&force=false`
com `Authorization: Bearer <token>`; acompanhar: `GET /api/v1/deployments/<deployment_uuid>` (status
`finished`/`failed`). Depois conferir `/api/saude`. O token enxerga os outros apps do servidor: mexer só no gestaopec.

### Voltar pra uma versão anterior

Coolify → app → troque a tag `:latest` pelo commit que funcionava
(`ghcr.io/assisruben/gestaoapp:<commit>`, a lista está em GitHub → Packages →
gestaoapp) → Redeploy. Depois volte pra `:latest`.

### Montar a imagem no computador

```
docker build --build-arg NEXT_PUBLIC_SUPABASE_URL=... --build-arg NEXT_PUBLIC_SUPABASE_ANON_KEY=... -t gestaoapp .
docker run --env-file .env.local -e BOT_FILA=false -p 3000:3000 gestaoapp
```

`BOT_FILA=false` no computador: senão a fila local disputa as conversas do
WhatsApp com a produção (é o mesmo banco).

## Saúde e monitoramento

- `GET /api/saude` (público, sem dado de fazenda): 200 com `versao` quando o
  banco responde e a fila do WhatsApp não tem conversa parada há mais de 2
  minutos; 503 com a lista de `problemas` se algo está errado. É o endereço pro
  monitor externo (UptimeRobot/Better Stack, aviso por e-mail).
- `GET /api/saude?vivo=1`: só "o servidor responde" — é o HEALTHCHECK do
  contêiner (Supabase fora do ar não pode derrubar o site).

## Antes do deploy por imagem (histórico)

Até 08/12/2026 o Easypanel puxava o GitHub e montava com Nixpacks (`npm start`).
De 08/12 até a mudança pro Coolify, o Easypanel rodava a imagem do GHCR, implantada pelo webhook
`EASYPANEL_DEPLOY_URL` (saiu do workflow em 15/12/2026).
