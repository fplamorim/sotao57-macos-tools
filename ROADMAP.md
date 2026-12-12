# Roadmap — SOTAO57 macOS Tools

## Próximo passo planejado (`v1.3.0`)

### Perfil Geral de Conta/Login, Logging e Integração Google
- **Objetivo:** Permitir que o utilizador faça login e autorize a sua conta Google (Gmail) e outros perfis diretamente no app, mantendo uma sessão autenticada e segura para uso transversal nas ferramentas (semelhante a operar no seu próprio navegador logado).
- **Motivação (observada na v1.2.4):** Ao tentar carregar preview/download de vídeos do YouTube via `yt-dlp`, o YouTube pode exigir autenticação (`Sign in to confirm you're not a bot. Use --cookies-from-browser or --cookies for the authentication.`).
- **Escopo previsto:**
  1. **Gestão de Perfil & Autorização (Google OAuth + Sessão Web):**
     - Tela/popover de **Perfil / Contas** no topo do app para conectar a conta Google (com pedido explícito de autorização e escopos mínimos necessários para APIs Google) e gerir sessão web autenticada (reaproveitando ou unificando o padrão de sessão persistente já usado em `Evidência Web`).
  2. **Integração de Cookies/Sessão no `Download Web` (`yt-dlp`):**
     - Opção explícita autorizada pelo utilizador para usar cookies do perfil logado (sessão do app ou navegador autorizado via `--cookies` / `--cookies-from-browser`) ao resolver previews e downloads do YouTube e outros sites que exijam sessão.
  3. **Logging estruturado geral:**
     - Painel/arquivo de logs operacionais por execução (sem gravar tokens, cookies ou credenciais em texto plano).
