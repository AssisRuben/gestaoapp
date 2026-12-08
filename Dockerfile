# Imagem do site (deploy/README.md). Montada pelo GitHub Actions (.github/workflows/imagem.yml) e
# publicada em ghcr.io/assisruben/gestaoapp; o Easypanel só baixa e roda.
#
# Só as variáveis NEXT_PUBLIC_* entram no build: o Next grava esses valores no código que vai pro
# navegador (são públicas de qualquer jeito). A service role, a chave da OpenAI e as da Evolution
# NUNCA entram aqui — são passadas pelo Easypanel quando o contêiner sobe (antes, o Nixpacks gravava
# a service role nas camadas da imagem).

FROM node:22-slim AS build
WORKDIR /app
ENV NEXT_TELEMETRY_DISABLED=1
COPY package.json package-lock.json ./
RUN npm ci
COPY . .
ARG NEXT_PUBLIC_SUPABASE_URL
ARG NEXT_PUBLIC_SUPABASE_ANON_KEY
# confere o FORMATO, não só se veio: em 08/12/2026 os dois secrets foram cadastrados com outro valor,
# a imagem saiu com o site sem conseguir falar com o Supabase (login e fila quebrados) e o valor
# ficou exposto no JavaScript público
RUN case "$NEXT_PUBLIC_SUPABASE_URL" in https://*.supabase.co|https://*.supabase.co/) ;; \
      *) echo "NEXT_PUBLIC_SUPABASE_URL inválida: deve ser https://<projeto>.supabase.co" && exit 1 ;; esac \
  && case "$NEXT_PUBLIC_SUPABASE_ANON_KEY" in eyJ*.*.*|sb_publishable_*) ;; \
      *) echo "NEXT_PUBLIC_SUPABASE_ANON_KEY inválida: deve ser a chave anon (eyJ...) ou publishable (sb_publishable_...)" && exit 1 ;; esac
RUN npm run build

FROM node:22-slim
WORKDIR /app
ENV NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 PORT=3000 HOSTNAME=0.0.0.0
COPY --from=build --chown=node:node /app/.next/standalone ./
COPY --from=build --chown=node:node /app/.next/static ./.next/static
COPY --from=build --chown=node:node /app/public ./public
# commit da imagem, mostrado em /api/saude (o GitHub Actions informa; montada à mão fica "dev")
ARG VERSAO=dev
ENV VERSAO=$VERSAO
USER node
EXPOSE 3000
# só "o servidor responde" (?vivo=1, sem banco): Supabase fora do ar não pode derrubar o contêiner
HEALTHCHECK --interval=30s --timeout=5s --start-period=40s \
  CMD node -e "fetch('http://127.0.0.1:3000/api/saude?vivo=1').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"
CMD ["node", "server.js"]
