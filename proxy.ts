import { NextResponse, type NextRequest } from "next/server";
import { updateSession } from "@/lib/supabase/proxy";

const PUBLIC_PATHS = [
  "/login",
  "/esqueci-senha",
  "/redefinir-senha",
  "/auth/confirm",
  "/auth/callback",
  // webhook da Evolution: quem chama é o servidor do WhatsApp (sem sessão); a rota confere o token
  "/api/whatsapp",
  // saúde do site: healthcheck do contêiner, monitor externo e conferência do deploy
  "/api/saude",
];

export async function proxy(request: NextRequest) {
  const { supabaseResponse, user } = await updateSession(request);

  const path = request.nextUrl.pathname;
  const isPublicPath = PUBLIC_PATHS.some(
    (publicPath) => path === publicPath || path.startsWith(`${publicPath}/`),
  );

  if (!user && !isPublicPath) {
    const url = request.nextUrl.clone();
    url.pathname = "/login";
    return NextResponse.redirect(url);
  }

  if (user && path === "/login") {
    const url = request.nextUrl.clone();
    url.pathname = "/";
    return NextResponse.redirect(url);
  }

  return supabaseResponse;
}

export const config = {
  matcher: [
    // sw.js e manifest.json precisam chegar como arquivo mesmo sem sessão (senão viram o /login);
    // api/saude é chamado a cada 30 s pelo healthcheck do contêiner e não precisa de sessão
    "/((?!_next/static|_next/image|favicon.ico|sw\\.js|manifest\\.json|api/saude|.*\\.(?:svg|png|jpg|jpeg|gif|webp)$).*)",
  ],
};
