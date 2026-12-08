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
RUN test -n "$NEXT_PUBLIC_SUPABASE_URL" && test -n "$NEXT_PUBLIC_SUPABASE_ANON_KEY" \
  || (echo "faltam NEXT_PUBLIC_SUPABASE_URL e NEXT_PUBLIC_SUPABASE_ANON_KEY no build" && exit 1)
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
