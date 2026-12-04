# Menu Azul — publicar a plataforma

Uma instalação serve todos os restaurantes:

| Endereço | O que é |
|---|---|
| `menuazul.igorcabral.dev.br/admin` | Seu painel: criar/bloquear restaurantes, equipe de cada um |
| `.../nome-do-restaurante` | Login da equipe (admin do restaurante, caixa, cozinha) |
| `.../nome-do-restaurante/codigo-da-mesa` | Cardápio da mesa (QR Code) |
| `.../nome-do-restaurante/menu` | Cardápio público, sem pedido por mesa |

## 1. Supabase (uma vez)
A ordem importa: o cadastro público é desligado **antes** de existir qualquer conta, e a conta de administrador é criada por você no painel (nunca pela internet).

1. Crie um projeto em supabase.com.
2. **Desligue o cadastro público.** Authentication > Sign In / Providers: desmarque *Allow new users to sign up*. Confira também que *Allow anonymous sign-ins* está desligado. (A chave pública do `web/config.js` é visível para qualquer pessoa; com o cadastro ligado, qualquer um poderia criar contas no seu projeto.)
3. **SQL Editor**: cole o conteúdo de `sql/schema.sql` e rode (deve responder `Success. No rows returned`). É seguro rodar de novo.
4. **Crie a conta do administrador.** Authentication > Users > Add user > *Create new user*: seu e-mail e uma senha longa (20 caracteres ou mais, de um gerenciador de senhas). Marque *Auto Confirm User*. Não use convite nem link mágico. Essa conta ainda **não** é administradora: criar uma conta não dá acesso a nada.
5. **Confira o estado antes de promover** (só leitura). No SQL Editor:
   ```sql
   select
     (select count(*) from public.plataforma_admins) as admins,
     has_table_privilege('anon', 'public.plataforma_admins', 'select,insert,update,delete') as anon_acessa,
     has_table_privilege('authenticated', 'public.plataforma_admins', 'select,insert,update,delete') as auth_acessa,
     (select relrowsecurity from pg_class where oid = 'public.plataforma_admins'::regclass) as rls,
     (select count(*) from pg_trigger t join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace
       where n.nspname = 'auth' and c.relname = 'users' and not t.tgisinternal) as triggers_em_auth_users,
     (select count(*) from auth.users) as contas_no_auth;
   ```
   O resultado esperado é `0 | false | false | true | 0 | 1`. Se vier diferente, **pare** e investigue antes de continuar (por exemplo, `contas_no_auth` maior que 1 significa que existe outra conta além da sua).
6. **Pegue o UUID da sua conta** e confira que o e-mail está confirmado:
   ```sql
   select id, email, email_confirmed_at from auth.users;
   ```
   Deve aparecer só a sua conta, com `email_confirmed_at` preenchido. Copie o valor de `id`.
7. **Promova a conta a administradora da plataforma**, pelo UUID (troque `COLE-O-UUID-AQUI`):
   ```sql
   insert into public.plataforma_admins (user_id)
   select id from auth.users
   where id = 'COLE-O-UUID-AQUI' and email_confirmed_at is not null
   returning user_id;
   ```
   Tem que voltar **exatamente 1 linha**. Se voltar 0 linhas, o UUID está errado ou o e-mail não está confirmado: não force, corrija a causa e repita. Este é o único jeito de criar um administrador da plataforma: não existe tela nem função que faça isso.
8. **Confira o resultado:**
   ```sql
   select a.user_id, u.email, u.email_confirmed_at
   from public.plataforma_admins a join auth.users u on u.id = a.user_id;
   ```
   Deve listar uma única linha, com o seu e-mail.
9. **Project Settings > API**: copie *Project URL* e a chave *anon/publishable* para o `web/config.js` (nunca a `service_role` nem a `secret`: elas dão acesso total ao banco e jamais entram no projeto).
10. **Teste o acesso** (depois do deploy da seção 2): abra `/admin`, tente entrar com uma senha errada (deve aparecer *E-mail ou senha incorretos*) e depois com a senha certa (deve abrir o painel).

Se aparecer *Esta conta não é administradora da plataforma*, o passo 7 não foi feito para essa conta. Para **remover** um administrador: `delete from public.plataforma_admins where user_id = 'UUID';` (mantenha sempre ao menos um).

## 2. GitHub + Cloudflare Workers (uma vez)
O site é um **Worker só com arquivos estáticos** (Workers Static Assets), configurado em `wrangler.jsonc`. Não é Cloudflare Pages.

1. `web/config.js` com a URL e a chave pública do Supabase (já preenchido). Faça commit e push.
2. Cloudflare > Workers & Pages > o Worker `menuazul` > **Settings > Build** (Workers Builds, ligado ao GitHub):
   - **Build command:** `npm run build:web`  ← gera a pasta `dist/` (sem isso o site fica em branco)
   - **Deploy command:** `npx wrangler deploy`  (padrão)
   - **Root directory:** `/`
   - O diretório de saída **não** se configura no painel: vem do `wrangler.jsonc` (`assets.directory = ./dist`).
3. Custom domain: Worker > Settings > Domains & Routes > `menuazul.igorcabral.dev.br`.
4. Cada push na branch principal faz build + deploy sozinho.

Como as rotas funcionam: `/admin`, `/restaurante`, `/restaurante/menu` e `/restaurante/codigo` não são arquivos. O `wrangler.jsonc` usa `not_found_handling: "single-page-application"`, então **navegações** (barra de endereço, QR Code) recebem o `index.html`. Pedidos sem arquivo que não são navegação (script, imagem, favicon) caem em `worker/index.js` e recebem **404 de verdade**.

Se o site aparecer em branco ou der 404: confira se o build command acima está preenchido e se o log mostra `dist/ gerado`. O log de deploy deve dizer `Read 3 files from the assets directory .../dist` (e não `web`).

Teste local (mesmo runtime do Cloudflare): `npm run build:web && npx wrangler dev`, depois abra http://127.0.0.1:8787/admin.

## 3. Cada novo restaurante
1. `/admin` → **Novo restaurante** (nome, endereço, login e senha do responsável).
2. No editor local (`editor.html`): monte o cardápio → aba **Plataforma** → entre com seu e-mail/senha → escolha o restaurante → **Publicar cardápio**.
3. O responsável entra em `/nome-do-restaurante`, cria as mesas, cadastra caixa e cozinha e imprime os QR Codes.

Mudou preço/foto? Edite no editor e publique de novo. O restaurante marca "esgotado" sozinho no painel dele.

## 3D / AR dos pratos
- **Banco:** rode de novo o `sql/schema.sql` (é seguro). Ele cria o bucket público `modelos` (até 20 MB, só `.glb`/`.usdz`) e a tabela `uso_3d`. O bucket `cardapios` continua só com fotos (5 MB).
- **Modelos:** no editor, abra o item > "Modelo 3D / AR" e envie o `.glb` escaneado. Texturas grandes são reduzidas automaticamente no navegador (meta de 5 MB); a geometria não é alterada.
- **Visualizador:** o `model-viewer` carrega do CDN do Google. Para hospedar no seu domínio, coloque `model-viewer.min.js` em `web/vendor/` e copie essa pasta para o `dist/` em `build-web.mjs` (o site tenta `/vendor/model-viewer.min.js` antes do CDN).
- **Uso:** o painel do restaurante > Relatórios mostra "Pratos mais vistos em 3D" (aberturas e toques em "Ver na sua mesa").

## Operação
- **Bloquear**: `/admin` → Bloquear. Todos perdem acesso na hora (equipe, cardápio e clientes) e nada é apagado.
- **Esqueceu a senha**: `/admin` → Equipe → Nova senha.
- **Trocar o endereço** de um restaurante invalida os QR Codes já impressos.
- Identidade visual: cores em `web/portal.css` (`:root`), nome/logo em `web/config.js` (`brand`).

## Testes
`npm test` (banco, plataforma, publicação e editor) e `npm run test:worker` (build + rotas servidas pelo Worker local). Não cobrem o Supabase/Cloudflare reais: no primeiro uso confira login em `/admin`, publicar uma foto e um pedido de ponta a ponta.


## Delivery e retirada no sistema, impressão, alertas do garçom

1. **Rode `sql/schema.sql` de novo no Supabase** (é seguro repetir). Ele cria `mesas.tipo`, `comandas.canal/contato/taxa_entrega`, `publico_pedir_delivery` e `caixa_delivery`.
2. **Ligar por restaurante:** no editor, aba Opções, marque "Receber delivery e retirada no sistema" e **publique de novo**. Taxa de entrega, pedido mínimo, formas de pagamento e os tipos aceitos (entrega/retirada) vêm do cardápio publicado e são conferidos no servidor.
3. **Como funciona:** o cliente monta o pedido em `/<slug>/menu`, informa nome, telefone, endereço e pagamento. O pedido cai no KDS (cartão com 🛵 Entrega ou 🛍 Retirada, telefone, endereço e troco) e na aba **Delivery** do caixa, que cuida do pagamento e do "Concluir pedido". O cliente acompanha pelo botão "🧾 Meu pedido". Limites: 3 pedidos por telefone em 30 min e 40 em 10 min por restaurante.
4. **Impressão:** KDS e caixa têm o botão **📄 58/80 mm** (vale por aparelho). O caixa imprime a conta com a taxa de entrega e os dados do cliente. A impressão sem janela de confirmação continua exigindo o Chrome/Edge com `--kiosk-printing`.
5. **Garçom:** banner vermelho/verde com "Entendi", alarme que se repete a cada 10 s até confirmar (ou abrir a mesa), tela sempre ligada e botão "Ativar avisos" (notificação do sistema com o app em segundo plano). Com a **tela bloqueada** só funciona push de verdade (Web Push), que fica para a próxima etapa.
6. **Página inicial:** reescrita como página de apresentação. Para o botão "Quero para o meu restaurante" abrir o seu WhatsApp, acrescente `whatsapp: '55479...'` dentro de `brand` em `web/config.js` (sem isso o botão leva ao seu site).

## Sugestões depois do pedido ("Combina com")

No editor, em cada prato (área expandida), o campo **Combina com** aceita até 3 pratos/bebidas. Ao enviar um pedido pela mesa, o cliente vê um cartão "Combina com …" com botão **+ Pedir também** (ex.: pediu Linguiça → sugere Chope). Se o campo estiver vazio, o sistema usa o que os clientes mais pedem juntos e, depois, os mais pedidos de outra categoria. Itens já pedidos ou esgotados não são sugeridos. Não exige mudança no SQL; basta republicar o cardápio.

## Assistente de IA (Gemini)

Painel do restaurante > **Assistente IA** (só administrador; some se a mensalidade estiver em atraso, como Relatórios). O dono pergunta sobre vendas, horários, combinações e promoções; a IA recebe só números agregados do restaurante (vendas, horários, pratos, preços), **sem nome, telefone ou endereço de clientes**.

Como funciona: o navegador chama `POST /api/ia` (Worker `worker/index.js`) com o token da sessão. O Worker chama `admin_ia_contexto` no Supabase (valida a sessão, aplica o limite semanal, consome 1 pergunta e devolve os dados) e só então chama o Gemini. Se o Gemini falhar, a pergunta é devolvida (`admin_ia_devolver`).

Para ativar:
1. Rode o `sql/schema.sql` de novo no Supabase (cria `ia_uso`, a coluna `restaurantes.ia_limite_semana` e as funções `admin_ia_*`).
2. Crie uma chave em https://aistudio.google.com/apikey (plano gratuito).
3. Cloudflare > Worker `menuazul` > **Settings > Variables and Secrets** > Add > tipo **Secret**, nome `GEMINI_API_KEY`, valor = a chave. (Nunca coloque a chave no GitHub nem no `wrangler.jsonc`.)
4. Modelos: `GEMINI_MODEL` no `wrangler.jsonc` aceita vários, separados por vírgula (o próximo é tentado quando o anterior está sem cota). O Google aposenta modelos (o `gemini-2.5-flash` já não atende contas novas): se o painel mostrar "HTTP 404 ... no longer available", troque pelo modelo que ele recomendar. Confira no AI Studio quais modelos e quantas requisições por dia o plano gratuito oferece hoje; esses números mudam.
5. Limite por restaurante (padrão **15 perguntas por semana**, renova na segunda-feira): `update restaurantes set ia_limite_semana = 30 where slug = 'pizza-boa';` (0 desliga).

Atenção: no plano gratuito do Gemini, o Google pode usar os dados enviados para melhorar os produtos dele. Por isso só vão dados agregados. Cite o uso de IA (Google Gemini) na Política de Privacidade e nos Termos. A cota gratuita é do seu projeto, somada entre todos os restaurantes: se o uso crescer, ative o faturamento no AI Studio (centavos por pergunta) ou reduza o limite semanal.

### Assistente IA: respostas em streaming, ações e desfazer

- **Streaming:** o texto aparece aos poucos (o Worker usa `streamGenerateContent`). O Worker espera no máximo 20 s pelo primeiro trecho e 20 s entre trechos (`GEMINI_TIMEOUT_MS`); se um modelo travar ou der erro, tenta o próximo da lista `GEMINI_MODEL`. Se falhar antes de mostrar qualquer coisa, a pergunta é devolvida. O dono tem os botões **Parar** e **Tentar de novo**.
- **Ações com botão:** a IA pode propor um **combo** ou uma **promoção temporária** (desconto de 5% a 50%, de 1 hora a 30 dias, opcionalmente só em certos dias/horários, ex.: happy hour). Aparece um cartão com **Aplicar**: nada acontece sem o clique. O servidor valida tudo de novo (`admin_ia_acao`), o resultado vale na hora para os clientes e dá para **Desfazer** (`admin_ia_desfazer`); a lista "Ações aplicadas pela IA" fica no fim da tela.
- **Como a promoção funciona:** o desconto vale no preço base/opção do item, não nos adicionais; no site aparece o preço antigo riscado e um selo; o pedido cobra o preço com desconto e a promoção vence sozinha. O Editor de cardápio mostra "Promoção ativa" com o botão **Encerrar agora**.
- **Como o combo funciona:** vira um item novo na categoria "Combos" (criada no topo, com destaque), com preço menor que a soma de 2 a 6 itens de preço único. Limites desta versão: o combo vai para o setor (cozinha/bar) do primeiro item e **não fica esgotado sozinho** se um dos itens acabar.
- Se o Editor de cardápio estiver aberto em outra aba durante uma ação, recarregue-o antes de publicar de novo (ele sobrescreve o cardápio com o que tem na tela).
- **Para ativar:** rode o `sql/schema.sql` de novo (coluna `cardapio.promo`, tabela `ia_acoes`, funções `admin_ia_acao`, `admin_ia_desfazer`, `admin_ia_acoes`) (republicar o cardápio não é necessário). Testes: `npm run test:ia` (Worker) e `test/ia_acoes.sql` (banco, rode com `psql`).
