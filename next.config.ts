import type { NextConfig } from "next";
import path from "node:path";

const nextConfig: NextConfig = {
  // imagem Docker enxuta (Dockerfile): .next/standalone traz só o que o servidor usa
  output: "standalone",
  poweredByHeader: false,
  turbopack: {
    root: path.join(__dirname),
  },
  // importação de planilha do rebanho (vacas/Importar) manda todas as linhas numa ação só
  experimental: {
    serverActions: { bodySizeLimit: "5mb" },
  },
};

export default nextConfig;
