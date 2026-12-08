#!/bin/sh
# Build da imagem (Dockerfile). Confere as duas variáveis públicas do Supabase antes do `next build`,
# porque o Next grava os valores no código que vai pro navegador.
#
# 08/12/2026: os secrets do GitHub foram cadastrados com outro valor; a imagem saiu sem conseguir
# falar com o Supabase (login e fila quebrados) e o valor ficou exposto no JavaScript público. Daí:
# - espaço e quebra de linha nas pontas são ignorados (vêm junto quando se copia uma linha);
# - valor fora do formato para o build, e a mensagem diz O QUE está errado sem mostrar o valor.
set -eu

# "sh docker/build.sh conferir" só confere (passo do GitHub Actions, que vira anotação do workflow)
modo=${1:-build}
# no GitHub Actions cada linha vira anotação (o resumo da execução mostra; não traz o valor)
dizer() { if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::error::$*"; else echo "$*"; fi; }

limpar() { printf '%s' "$1" | tr -d ' \t\r\n'; }
sim_nao() { if eval "$1"; then echo sim; else echo não; fi; }

url=$(limpar "${NEXT_PUBLIC_SUPABASE_URL:-}")
chave=$(limpar "${NEXT_PUBLIC_SUPABASE_ANON_KEY:-}")
erro=0

case "$url" in
  https://*.supabase.co | https://*.supabase.co/) ;;
  *)
    erro=1
    dizer "NEXT_PUBLIC_SUPABASE_URL fora do formato https://<projeto>.supabase.co"
    dizer "  tamanho: ${#url} caracteres"
    dizer "  começa com https://: $(sim_nao 'case "$url" in https://*) true;; *) false;; esac')"
    dizer "  termina com .supabase.co: $(sim_nao 'case "$url" in *.supabase.co|*.supabase.co/) true;; *) false;; esac')"
    dizer "  tem o nome da variável ou '=' junto: $(sim_nao 'case "$url" in *=*|*NEXT_PUBLIC*) true;; *) false;; esac')"
    dizer "  tem aspas: $(printf '%s' "$url" | grep -q "[\"']" && echo sim || echo não)"
    ;;
esac

case "$chave" in
  eyJ*.*.* | sb_publishable_*) ;;
  *)
    erro=1
    dizer "NEXT_PUBLIC_SUPABASE_ANON_KEY fora do formato (chave anon eyJ... ou publishable sb_publishable_...)"
    dizer "  tamanho: ${#chave} caracteres"
    dizer "  começa com eyJ: $(sim_nao 'case "$chave" in eyJ*) true;; *) false;; esac')"
    dizer "  tem o nome da variável ou '=' junto: $(sim_nao 'case "$chave" in *NEXT_PUBLIC*|*=*=*) true;; *) false;; esac')"
    ;;
esac

if [ "$erro" -ne 0 ]; then
  dizer "Corrija em GitHub → Settings → Secrets and variables → Actions (só o valor, sem o nome e sem =) e rode a Imagem Docker de novo."
  exit 1
fi

if [ "$modo" = "conferir" ]; then
  echo "secrets do build no formato certo"
  exit 0
fi

NEXT_PUBLIC_SUPABASE_URL="$url" NEXT_PUBLIC_SUPABASE_ANON_KEY="$chave" exec npm run build
