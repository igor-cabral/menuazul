-- =====================================================================
--  Plataforma de cardápios + pedidos por mesa — schema multi-restaurante (Supabase)
--  Cole no SQL Editor do Supabase e clique em Run. É seguro rodar de novo.
--
--  Segurança: tabelas FECHADAS para o navegador (RLS ligado, sem permissões).
--  Tudo passa por funções (RPC) que validam quem chama:
--    - cliente da mesa  : token da comanda (sem login)
--    - equipe           : usuário + senha do restaurante -> sessão de 12h
--    - dono da plataforma: Supabase Auth (e-mail+senha) listado em plataforma_admins
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------- tabelas ----------
create table if not exists plataforma_admins (user_id uuid primary key);

create table if not exists restaurantes (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  nome text not null,
  ativo boolean not null default true,
  motivo_bloqueio text,
  taxa_servico numeric(5,2) not null default 10 check (taxa_servico between 0 and 100),
  abertura_automatica boolean not null default false,
  fuso text not null default 'America/Sao_Paulo',
  seq_pedido int not null default 0,
  cardapio jsonb,
  publicado_em timestamptz,
  criado_em timestamptz not null default now()
);

create table if not exists usuarios (
  id uuid primary key default gen_random_uuid(),
  restaurante_id uuid not null references restaurantes(id) on delete cascade,
  login text not null,
  nome text not null,
  papel text not null check (papel in ('admin','caixa','cozinha','garcom')),
  senha_hash text not null,
  ativo boolean not null default true,
  criado_em timestamptz not null default now(),
  unique (restaurante_id, login)
);

create table if not exists staff_sessoes (
  token uuid primary key default gen_random_uuid(),
  usuario_id uuid not null references usuarios(id) on delete cascade,
  restaurante_id uuid not null references restaurantes(id) on delete cascade,
  papel text not null,
  expira_em timestamptz not null
);

create table if not exists login_falhas (
  id bigserial primary key,
  chave text not null,
  em timestamptz not null default now()
);
create index if not exists login_falhas_chave on login_falhas (chave, em);

create table if not exists mesas (
  id uuid primary key default gen_random_uuid(),
  restaurante_id uuid not null references restaurantes(id) on delete cascade,
  numero text not null,
  codigo text not null,
  ativa boolean not null default true,
  criada_em timestamptz not null default now(),
  unique (restaurante_id, numero),
  unique (restaurante_id, codigo)
);

create table if not exists cardapio (
  restaurante_id uuid not null references restaurantes(id) on delete cascade,
  id text not null,
  nome text not null,
  preco numeric(10,2),
  variantes jsonb not null default '[]',
  adicionais jsonb not null default '[]',
  esgotado boolean not null default false,
  primary key (restaurante_id, id)
);

-- cada vez que um item é marcado/desmarcado como esgotado (alimenta o relatório "itens que mais esgotam")
create table if not exists esgotado_log (
  id bigserial primary key,
  restaurante_id uuid not null references restaurantes(id) on delete cascade,
  item_id text not null,
  esgotado boolean not null,
  em timestamptz not null default now()
);
create index if not exists esgotado_log_rest on esgotado_log (restaurante_id, em);

create table if not exists comandas (
  id uuid primary key default gen_random_uuid(),
  mesa_id uuid not null references mesas(id),
  status text not null default 'aberta' check (status in ('aberta','encerrada')),
  aberta_em timestamptz not null default now(),
  encerrada_em timestamptz,
  taxa_servico numeric(5,2) not null default 0,
  desconto numeric(10,2) not null default 0 check (desconto >= 0),
  conta_pedida boolean not null default false
);
-- delivery e retirada: a mesa do salão continua com UMA comanda aberta por mesa; pedidos de delivery/retirada usam uma mesa virtual
-- (oculta, ativa = false) e uma comanda por pedido, com os dados do cliente em "contato" e a taxa de entrega à parte
alter table mesas add column if not exists tipo text not null default 'mesa';
alter table mesas drop constraint if exists mesas_tipo_check;
alter table mesas add constraint mesas_tipo_check check (tipo in ('mesa','delivery','retirada'));
alter table comandas add column if not exists canal text not null default 'mesa';
alter table comandas drop constraint if exists comandas_canal_check;
alter table comandas add constraint comandas_canal_check check (canal in ('mesa','delivery','retirada'));
alter table comandas add column if not exists contato jsonb;
alter table comandas add column if not exists taxa_entrega numeric(10,2) not null default 0;
alter table comandas drop constraint if exists comandas_taxa_entrega_check;
alter table comandas add constraint comandas_taxa_entrega_check check (taxa_entrega >= 0);
drop index if exists comanda_aberta_unica;
create unique index comanda_aberta_unica on comandas (mesa_id) where status = 'aberta' and canal = 'mesa';
create index if not exists comandas_canal_aberta on comandas (mesa_id) where status = 'aberta' and canal <> 'mesa';
-- cliente chamou o garçom (fica até o garçom atender)
alter table comandas add column if not exists chamado_em timestamptz;
alter table comandas add column if not exists chamado_por text;
-- bancos criados antes do papel "garcom": troca a regra do papel
alter table usuarios drop constraint if exists usuarios_papel_check;
alter table usuarios add constraint usuarios_papel_check check (papel in ('admin','caixa','cozinha','garcom'));

create table if not exists clientes (
  id uuid primary key default gen_random_uuid(),
  comanda_id uuid not null references comandas(id) on delete cascade,
  nome text not null,
  token uuid not null unique default gen_random_uuid(),
  criado_em timestamptz not null default now()
);
create index if not exists clientes_comanda on clientes (comanda_id);

create table if not exists pedidos (
  id uuid primary key default gen_random_uuid(),
  numero int not null,
  comanda_id uuid not null references comandas(id) on delete cascade,
  cliente_id uuid references clientes(id) on delete set null,
  status text not null default 'novo' check (status in ('novo','preparando','pronto','entregue','cancelado')),
  obs text,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create index if not exists pedidos_comanda on pedidos (comanda_id);
create index if not exists pedidos_status on pedidos (status) where status in ('novo','preparando','pronto');
-- horários do preparo (alimentam o relatório de tempo médio; pedidos antigos ficam sem esses dados)
alter table pedidos add column if not exists preparando_em timestamptz;
alter table pedidos add column if not exists pronto_em timestamptz;

create table if not exists pedido_itens (
  id uuid primary key default gen_random_uuid(),
  ordem bigserial,
  pedido_id uuid not null references pedidos(id) on delete cascade,
  item_id text not null,
  nome text not null,
  variante text,
  adicionais jsonb not null default '[]',
  qtd int not null check (qtd between 1 and 50),
  preco_unit numeric(10,2) not null check (preco_unit >= 0),
  obs text
);
create index if not exists itens_pedido on pedido_itens (pedido_id);

create table if not exists pagamentos (
  id uuid primary key default gen_random_uuid(),
  comanda_id uuid not null references comandas(id) on delete cascade,
  metodo text not null check (metodo in ('dinheiro','credito','debito','pix','outro')),
  valor numeric(10,2) not null check (valor > 0),
  nome text,
  em timestamptz not null default now()
);
create index if not exists pagamentos_comanda on pagamentos (comanda_id);

-- ---------- internas (nunca expostas) ----------
-- ---------- setores de KDS (cozinha, bar, ...) ----------
-- O admin cria os setores, escolhe para qual setor vai cada item do cardápio e cria os usuários de cada KDS.
create table if not exists setores (
  id uuid primary key default gen_random_uuid(),
  restaurante_id uuid not null references restaurantes(id) on delete cascade,
  nome text not null,
  padrao boolean not null default false,   -- recebe os itens sem setor definido
  criado_em timestamptz not null default now(),
  unique (restaurante_id, nome)
);
create unique index if not exists setor_padrao_unico on setores (restaurante_id) where padrao;
alter table setores enable row level security;
alter table cardapio add column if not exists setor_id uuid references setores(id) on delete set null;
alter table usuarios add column if not exists setor_id uuid references setores(id) on delete set null;   -- KDS: só vê os pedidos do seu setor (vazio = vê todos)
alter table pedidos add column if not exists setor_id uuid references setores(id) on delete set null;
alter table pedidos add column if not exists lote uuid;                    -- pedidos criados juntos (um por setor)
alter table pedido_itens add column if not exists origem text;             -- 'sugestao' = veio da sugestão do carrinho
alter table restaurantes add column if not exists populares jsonb;         -- cache dos itens mais pedidos (1 h)
alter table restaurantes add column if not exists populares_em timestamptz;

-- ---------- cobrança da plataforma (mensalidade, implantação, comissão do vendedor) ----------
alter table restaurantes add column if not exists mensalidade numeric(10,2) not null default 159.90 check (mensalidade >= 0);
alter table restaurantes add column if not exists implantacao numeric(10,2) not null default 100 check (implantacao >= 0);
alter table restaurantes add column if not exists implantacao_paga_em date;
alter table restaurantes add column if not exists proximo_vencimento date;     -- vazio = sem cobrança configurada (nunca limita nem suspende)
alter table restaurantes add column if not exists vendedor text;
alter table restaurantes add column if not exists comissao_pct numeric(5,2) not null default 35 check (comissao_pct between 0 and 100);
alter table restaurantes add column if not exists cancelado_em date;
create table if not exists pagamentos_plano (
  id bigserial primary key,
  restaurante_id uuid not null references restaurantes(id) on delete cascade,
  tipo text not null check (tipo in ('mensalidade','implantacao')),
  valor numeric(10,2) not null check (valor > 0),
  tarifa numeric(10,2) not null default 0 check (tarifa >= 0),   -- tarifa do meio de pagamento (a comissão é sobre valor - tarifa)
  comissao_pct numeric(5,2) not null default 0,                 -- % do vendedor na data do recebimento
  recebido_em date not null,
  obs text,
  estornado boolean not null default false,
  criado_em timestamptz not null default now()
);
create index if not exists pagamentos_plano_rest on pagamentos_plano (restaurante_id, recebido_em);
alter table pagamentos_plano enable row level security;

-- Situação da mensalidade pelos dias sem pagamento registrado após o vencimento:
-- 1–7 tolerância · 8–14 aviso · 15–29 recursos premium desativados · 30+ acesso suspenso (os dados ficam guardados).
create or replace function _cobranca_estado(p_venc date, p_fuso text, p_cancelado date, p_ativo boolean) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
declare v_dias int := 0; v_sit text;
begin
  if p_venc is not null then v_dias := greatest(0, (now() at time zone coalesce(p_fuso, 'America/Sao_Paulo'))::date - p_venc); end if;
  v_sit := case
    when p_cancelado is not null then 'cancelado'
    when not coalesce(p_ativo, true) then 'bloqueado'
    when p_venc is null then 'sem_cobranca'
    when v_dias = 0 then 'em_dia'
    when v_dias <= 7 then 'tolerancia'
    when v_dias <= 14 then 'aviso'
    when v_dias <= 29 then 'limitado'
    else 'suspenso' end;
  return jsonb_build_object('dias', v_dias, 'situacao', v_sit);
end $$;

-- 0 = normal · 1 = recursos premium desativados · 2 = acesso suspenso
create or replace function _cobranca_nivel(p_venc date, p_fuso text) returns int
language sql stable set search_path = public, pg_temp as $$
  select case when p_venc is null then 0
              when (now() at time zone coalesce(p_fuso, 'America/Sao_Paulo'))::date - p_venc >= 30 then 2
              when (now() at time zone coalesce(p_fuso, 'America/Sao_Paulo'))::date - p_venc >= 15 then 1
              else 0 end
$$;

create or replace function _premium(p_rest uuid) returns void
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare r restaurantes;
begin
  select * into r from restaurantes where id = p_rest;
  if _cobranca_nivel(r.proximo_vencimento, r.fuso) >= 1 then
    raise exception 'Recurso indisponível: mensalidade em atraso. Fale com o suporte.';
  end if;
end $$;

-- ---------- cardápio por horário ----------
-- janela = {"dias":[0..6] (0 = domingo; vazio = todos), "de":"HH:MM", "ate":"HH:MM"}; "de" maior que "ate" atravessa a meia-noite.
alter table cardapio add column if not exists janela jsonb;
-- promo = {"pct":20,"ate":"2026-12-05T23:00:00Z","janela":{"dias":[],"de":"18:00","ate":"20:00"}|null}: desconto % no preço base/opção enquanto ate > agora (e dentro da janela, se houver)
alter table cardapio add column if not exists promo jsonb;
alter table comandas add column if not exists chamados_n int not null default 0;          -- limite de chamados ao garçom
alter table comandas add column if not exists chamados_desde timestamptz;

create or replace function _na_janela(p_j jsonb, p_fuso text) returns boolean
language plpgsql stable set search_path = public, pg_temp as $$
declare v_agora timestamp := now() at time zone coalesce(p_fuso, 'America/Sao_Paulo'); v_t time := v_agora::time;
  v_dow int := extract(dow from v_agora)::int; v_de time; v_ate time; v_dias jsonb;
begin
  if p_j is null or jsonb_typeof(p_j) <> 'object' then return true; end if;
  v_de := coalesce(nullif(p_j->>'de', ''), '00:00')::time; v_ate := coalesce(nullif(p_j->>'ate', ''), '23:59')::time; v_dias := p_j->'dias';
  if v_de <= v_ate then
    return (v_dias is null or jsonb_array_length(v_dias) = 0 or v_dias @> to_jsonb(v_dow)) and v_t >= v_de and v_t <= v_ate;
  end if;
  return (v_t >= v_de and (v_dias is null or jsonb_array_length(v_dias) = 0 or v_dias @> to_jsonb(v_dow)))
      or (v_t <= v_ate and (v_dias is null or jsonb_array_length(v_dias) = 0 or v_dias @> to_jsonb((v_dow + 6) % 7)));
end $$;

create or replace function _janela_texto(p_j jsonb) returns text
language sql immutable set search_path = public, pg_temp as $$
  select 'das ' || coalesce(nullif(p_j->>'de', ''), '00:00') || ' às ' || coalesce(nullif(p_j->>'ate', ''), '23:59')
         || case when p_j->'dias' is null or jsonb_array_length(p_j->'dias') = 0 then '' else ' (' || (
              select string_agg((array['dom','seg','ter','qua','qui','sex','sáb'])[d::int + 1], ', ' order by d::int) from jsonb_array_elements_text(p_j->'dias') d) || ')' end
$$;

-- ---------- vendedor (parceiro comercial): login só de leitura ----------
create table if not exists plataforma_vendedores (
  user_id uuid primary key,
  nome text not null unique,            -- igual ao campo "vendedor" dos restaurantes dele
  email text,
  criado_em timestamptz not null default now()
);
alter table plataforma_vendedores enable row level security;

-- ---------- termos de uso e política de privacidade ----------
create or replace function _termos_versao() returns text language sql immutable as $$ select '2026-11-11'::text $$;
create table if not exists aceites_termos (
  usuario_id uuid not null references usuarios(id) on delete cascade,
  versao text not null,
  aceito_em timestamptz not null default now(),
  primary key (usuario_id, versao)
);
alter table aceites_termos enable row level security;

-- ---------- consulta por mudança (reduz tráfego e CPU das telas que atualizam sozinhas) ----------
-- A tela manda o hash da última resposta que recebeu (p_hash). Se nada mudou, o servidor responde só {"sem_mudanca":true}.
-- O campo "agora" (relógio) fica fora do hash, porque muda a cada chamada.
create or replace function _delta(p_json jsonb, p_hash text) returns jsonb
language sql immutable set search_path = public, pg_temp as $$
  select case when p_hash is not null and md5((p_json - 'agora')::text) = p_hash
              then jsonb_build_object('sem_mudanca', true, 'h', p_hash)
              else p_json || jsonb_build_object('h', md5((p_json - 'agora')::text)) end
$$;

-- índices para relatórios e limpeza por data
create index if not exists comandas_encerrada on comandas (encerrada_em) where status = 'encerrada';
create index if not exists pedidos_criado on pedidos (criado_em);
create index if not exists pagamentos_em on pagamentos (em);
create index if not exists staff_sessoes_exp on staff_sessoes (expira_em);

create or replace function _sessao(p_token uuid, p_papeis text[]) returns staff_sessoes
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare s staff_sessoes; v_rest_ativo boolean; v_user_ativo boolean;
begin
  select * into s from staff_sessoes where token = p_token and expira_em > now();
  if not found then raise exception 'sessao_invalida'; end if;
  select r.ativo and _cobranca_nivel(r.proximo_vencimento, r.fuso) < 2, u.ativo into v_rest_ativo, v_user_ativo
    from restaurantes r, usuarios u where r.id = s.restaurante_id and u.id = s.usuario_id;
  if not coalesce(v_user_ativo, false) then raise exception 'sessao_invalida'; end if;
  if not v_rest_ativo then raise exception 'restaurante_bloqueado'; end if;
  if not (s.papel = any (p_papeis)) then raise exception 'sessao_invalida'; end if;
  return s;
end $$;

create or replace function _plataforma() returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if auth.uid() is null or not exists (select 1 from plataforma_admins where user_id = auth.uid()) then
    raise exception 'sem_permissao';
  end if;
end $$;

create or replace function _rest_publico(p_slug text) returns restaurantes
language plpgsql security definer set search_path = public, pg_temp as $$
declare r restaurantes;
begin
  select * into r from restaurantes where slug = lower(coalesce(p_slug, ''));
  if not found then raise exception 'restaurante_inexistente'; end if;
  if not r.ativo or _cobranca_nivel(r.proximo_vencimento, r.fuso) >= 2 then raise exception 'restaurante_bloqueado'; end if;
  return r;
end $$;

create or replace function _cliente(p_token uuid) returns clientes
language plpgsql security definer set search_path = public, pg_temp as $$
declare cl clientes; v_ativo boolean;
begin
  select * into cl from clientes where token = p_token;
  if not found then raise exception 'sessao_invalida'; end if;
  select r.ativo and _cobranca_nivel(r.proximo_vencimento, r.fuso) < 2 into v_ativo from comandas c join mesas m on m.id = c.mesa_id join restaurantes r on r.id = m.restaurante_id where c.id = cl.comanda_id;
  if not v_ativo then raise exception 'restaurante_bloqueado'; end if;
  return cl;
end $$;

-- confere que a comanda pertence ao restaurante da sessão
create or replace function _comanda_do(p_comanda uuid, p_rest uuid) returns comandas
language plpgsql security definer set search_path = public, pg_temp as $$
declare c comandas;
begin
  select c2.* into c from comandas c2 join mesas m on m.id = c2.mesa_id where c2.id = p_comanda and m.restaurante_id = p_rest;
  if not found then raise exception 'Conta não encontrada'; end if;
  return c;
end $$;

create or replace function _novo_codigo() returns text
language sql volatile set search_path = public, extensions, pg_temp as $$
  select lower(substr(translate(encode(gen_random_bytes(9), 'base64'), '+/=lIO01', 'abcdefgh'), 1, 8))
$$;

create or replace function _totais(p_comanda uuid) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  with c as (select * from comandas where id = p_comanda),
  s as (
    select coalesce(sum(i.preco_unit * i.qtd), 0)::numeric(12,2) as sub
    from pedidos p join pedido_itens i on i.pedido_id = p.id
    where p.comanda_id = p_comanda and p.status <> 'cancelado'
  ),
  pg as (select coalesce(sum(valor), 0)::numeric(12,2) as pago from pagamentos where comanda_id = p_comanda),
  t as (
    select s.sub, c.taxa_servico, c.desconto, c.taxa_entrega, pg.pago, round(s.sub * c.taxa_servico / 100, 2) as taxa
    from c, s, pg
  )
  select jsonb_build_object(
    'subtotal', sub, 'taxa_pct', taxa_servico, 'taxa', taxa, 'desconto', desconto, 'taxa_entrega', taxa_entrega,
    'total', greatest(sub + taxa + taxa_entrega - desconto, 0), 'pago', pago,
    'saldo', greatest(sub + taxa + taxa_entrega - desconto, 0) - pago
  ) from t
$$;

create or replace function _pedidos_json(p_comanda uuid) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', p.id, 'numero', p.numero, 'status', p.status, 'criado_em', p.criado_em, 'obs', p.obs,
    'cliente_id', p.cliente_id, 'cliente', cl.nome, 'setor', st.nome,
    'itens', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', i.id, 'nome', i.nome, 'variante', i.variante, 'adicionais', i.adicionais,
        'qtd', i.qtd, 'preco_unit', i.preco_unit, 'obs', i.obs) order by i.ordem), '[]'::jsonb)
      from pedido_itens i where i.pedido_id = p.id)
  ) order by p.criado_em, p.numero), '[]'::jsonb)
  from pedidos p left join clientes cl on cl.id = p.cliente_id left join setores st on st.id = p.setor_id
  where p.comanda_id = p_comanda
$$;

create or replace function _clientes_json(p_comanda uuid) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', c.id, 'nome', c.nome,
    'subtotal', (select coalesce(sum(i.preco_unit * i.qtd), 0)
                 from pedidos p join pedido_itens i on i.pedido_id = p.id
                 where p.cliente_id = c.id and p.status <> 'cancelado')
  ) order by c.criado_em), '[]'::jsonb)
  from clientes c where c.comanda_id = p_comanda
$$;

-- cria ou edita usuário de um restaurante (usado pelo admin do restaurante e pela plataforma)
create or replace function _usuario_salvar(p_rest uuid, p_id uuid, p_login text, p_nome text, p_papel text,
                                           p_senha text, p_ativo boolean, p_ator uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_login text := lower(trim(coalesce(p_login, ''))); v_nome text := left(trim(coalesce(p_nome, '')), 60); u usuarios;
begin
  if p_papel not in ('admin','caixa','cozinha','garcom') then raise exception 'Papel inválido'; end if;
  if v_nome = '' then raise exception 'Informe o nome'; end if;
  if p_senha is not null and p_senha <> '' and (length(p_senha) < 6 or length(p_senha) > 72) then
    raise exception 'A senha deve ter de 6 a 72 caracteres';
  end if;
  if p_id is null then
    if v_login !~ '^[a-z0-9._-]{3,30}$' then raise exception 'Login: 3 a 30 letras minúsculas, números, ponto, hífen ou _'; end if;
    if p_senha is null or p_senha = '' then raise exception 'Informe a senha'; end if;
    if (select count(*) from usuarios where restaurante_id = p_rest) >= 50 then raise exception 'Limite de 50 usuários'; end if;
    insert into usuarios (restaurante_id, login, nome, papel, senha_hash, ativo)
    values (p_rest, v_login, v_nome, p_papel, crypt(p_senha, gen_salt('bf', 10)), coalesce(p_ativo, true));
  else
    select * into u from usuarios where id = p_id and restaurante_id = p_rest;
    if not found then raise exception 'Usuário não encontrado'; end if;
    if p_ator = p_id and (p_papel <> u.papel or not coalesce(p_ativo, true)) then
      raise exception 'Você não pode rebaixar ou desativar o seu próprio usuário';
    end if;
    update usuarios set nome = v_nome, papel = p_papel, ativo = coalesce(p_ativo, ativo),
           senha_hash = case when p_senha is null or p_senha = '' then senha_hash else crypt(p_senha, gen_salt('bf', 10)) end
     where id = p_id;
    if not exists (select 1 from usuarios where restaurante_id = p_rest and papel = 'admin' and ativo) then
      raise exception 'O restaurante precisa ter pelo menos um administrador ativo';
    end if;
    if p_papel <> u.papel or not coalesce(p_ativo, true) or (p_senha is not null and p_senha <> '') then
      delete from staff_sessoes where usuario_id = p_id;
    end if;
  end if;
  return jsonb_build_object('ok', true);
exception when unique_violation then
  raise exception 'Já existe um usuário com esse login';
end $$;

create or replace function _usuarios_json(p_rest uuid) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'login', u.login, 'nome', u.nome, 'papel', u.papel, 'ativo', u.ativo,
                                               'setor_id', u.setor_id, 'setor', st.nome)
         order by u.papel, u.login), '[]'::jsonb)
    from usuarios u left join setores st on st.id = u.setor_id where u.restaurante_id = p_rest
$$;

-- ---------- público ----------
create or replace function publico_restaurante(p_slug text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare r restaurantes;
begin
  select * into r from restaurantes where slug = lower(coalesce(p_slug, ''));
  if not found then raise exception 'restaurante_inexistente'; end if;
  return jsonb_build_object('nome', r.nome, 'slug', r.slug, 'ativo', r.ativo and _cobranca_nivel(r.proximo_vencimento, r.fuso) < 2,
    'cor', r.cardapio #>> '{theme,primary}', 'logo', r.cardapio ->> 'logo');
end $$;

create or replace function publico_cardapio(p_slug text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare r restaurantes;
begin
  r := _rest_publico(p_slug);
  if r.cardapio is null then raise exception 'cardapio_nao_publicado'; end if;
  return jsonb_build_object('nome', r.nome, 'slug', r.slug, 'modelo', r.cardapio,
    'esgotados', coalesce((select jsonb_agg(id) from cardapio where restaurante_id = r.id and esgotado), '[]'::jsonb));
end $$;

create or replace function publico_info(p_slug text, p_codigo text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare r restaurantes; m mesas; c comandas;
begin
  r := _rest_publico(p_slug);
  select * into m from mesas where restaurante_id = r.id and codigo = p_codigo and ativa;
  if not found then raise exception 'mesa_invalida'; end if;
  select * into c from comandas where mesa_id = m.id and status = 'aberta';
  return jsonb_build_object('mesa', jsonb_build_object('numero', m.numero), 'aberta', c.id is not null,
                            'abertura_automatica', r.abertura_automatica, 'nome', r.nome);
end $$;

create or replace function publico_entrar(p_slug text, p_codigo text, p_nome text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare r restaurantes; m mesas; c comandas; v_nome text := left(trim(coalesce(p_nome, '')), 40); cl clientes;
begin
  if v_nome = '' then raise exception 'Informe seu nome'; end if;
  r := _rest_publico(p_slug);
  select * into m from mesas where restaurante_id = r.id and codigo = p_codigo and ativa;
  if not found then raise exception 'mesa_invalida'; end if;
  select * into c from comandas where mesa_id = m.id and status = 'aberta';
  if not found then
    if not r.abertura_automatica then raise exception 'mesa_fechada'; end if;
    insert into comandas (mesa_id, taxa_servico) values (m.id, r.taxa_servico) returning * into c;
  end if;
  if (select count(*) from clientes where comanda_id = c.id) >= 30 then
    raise exception 'Muitas pessoas nesta mesa. Chame o atendente.';
  end if;
  insert into clientes (comanda_id, nome) values (c.id, v_nome) returning * into cl;
  return jsonb_build_object('cliente_token', cl.token, 'cliente_id', cl.id, 'comanda_id', c.id, 'nome', cl.nome);
end $$;

drop function if exists publico_estado(uuid);
create or replace function publico_estado(p_cliente_token uuid, p_hash text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare cl clientes; c comandas; m mesas;
begin
  cl := _cliente(p_cliente_token);
  select * into c from comandas where id = cl.comanda_id;
  select * into m from mesas where id = c.mesa_id;
  if c.status <> 'aberta' then
    return jsonb_build_object('mesa', jsonb_build_object('numero', m.numero), 'comanda', jsonb_build_object('status', c.status));
  end if;
  return _delta(jsonb_build_object(
    'mesa', jsonb_build_object('numero', m.numero),
    'comanda', jsonb_build_object('id', c.id, 'status', c.status, 'conta_pedida', c.conta_pedida, 'chamado', c.chamado_em is not null, 'canal', c.canal),
    'eu', jsonb_build_object('id', cl.id, 'nome', cl.nome),
    'clientes', _clientes_json(c.id), 'pedidos', _pedidos_json(c.id), 'totais', _totais(c.id)), p_hash);
end $$;

create or replace function publico_pedir(p_cliente_token uuid, p_itens jsonb, p_obs text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare cl clientes; c comandas;
begin
  cl := _cliente(p_cliente_token);
  select * into c from comandas where id = cl.comanda_id;
  if c.status <> 'aberta' then raise exception 'conta_encerrada'; end if;
  if (select count(distinct coalesce(lote, id)) from pedidos where cliente_id = cl.id and criado_em > now() - interval '1 minute') >= 6 then
    raise exception 'Muitos pedidos seguidos. Aguarde um instante.';
  end if;
  return _criar_pedido(c.id, cl.id, p_itens, p_obs);
end $$;

create or replace function publico_cancelar(p_cliente_token uuid, p_pedido uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare cl clientes;
begin
  cl := _cliente(p_cliente_token);
  update pedidos set status = 'cancelado', atualizado_em = now()
   where id = p_pedido and cliente_id = cl.id and status = 'novo';
  if not found then raise exception 'Este pedido não pode mais ser cancelado (a cozinha já começou).'; end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function publico_pedir_conta(p_cliente_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare cl clientes;
begin
  cl := _cliente(p_cliente_token);
  update comandas set conta_pedida = true where id = cl.comanda_id and status = 'aberta';
  return jsonb_build_object('ok', true);
end $$;

-- ---------- equipe: login ----------
create or replace function staff_login(p_slug text, p_login text, p_senha text) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare r restaurantes; u usuarios; v_chave text; v_login text := lower(trim(coalesce(p_login, ''))); v_token uuid; v_exp timestamptz := now() + interval '12 hours';
begin
  delete from login_falhas where em < now() - interval '1 day';
  delete from staff_sessoes where expira_em < now();
  select * into r from restaurantes where slug = lower(coalesce(p_slug, ''));
  if not found then return jsonb_build_object('ok', false, 'erro', 'Restaurante não encontrado'); end if;
  if not r.ativo or _cobranca_nivel(r.proximo_vencimento, r.fuso) >= 2 then
    return jsonb_build_object('ok', false, 'erro', 'Acesso indisponível. Fale com o suporte.', 'bloqueado', true);
  end if;
  v_chave := r.id::text || ':' || v_login;
  if (select count(*) from login_falhas where chave = v_chave and em > now() - interval '10 minutes') >= 5
     or (select count(*) from login_falhas where chave like r.id::text || ':%' and em > now() - interval '10 minutes') >= 40 then
    return jsonb_build_object('ok', false, 'bloqueado_tentativas', true, 'erro', 'Muitas tentativas erradas. Tente de novo em ' || greatest(1, ceil(extract(epoch from (
      coalesce((select min(em) from (select em from login_falhas where chave = v_chave and em > now() - interval '10 minutes' order by em desc limit 5) q), now()) + interval '10 minutes' - now())) / 60)::int) || ' minuto(s).');
  end if;
  select * into u from usuarios where restaurante_id = r.id and login = v_login and ativo;
  if not found or u.senha_hash <> crypt(coalesce(p_senha, ''), u.senha_hash) then
    insert into login_falhas (chave) values (v_chave);
    return jsonb_build_object('ok', false, 'erro', 'Usuário ou senha incorretos. ' ||
      case when (select count(*) from login_falhas where chave = v_chave and em > now() - interval '10 minutes') >= 5 then 'Acesso bloqueado por 10 minutos.'
           else 'Restam ' || (5 - (select count(*) from login_falhas where chave = v_chave and em > now() - interval '10 minutes'))::int || ' tentativa(s).' end);
  end if;
  insert into staff_sessoes (usuario_id, restaurante_id, papel, expira_em) values (u.id, r.id, u.papel, v_exp) returning token into v_token;
  return jsonb_build_object('ok', true, 'token', v_token, 'papel', u.papel, 'expira_em', v_exp,
                            'usuario', jsonb_build_object('id', u.id, 'nome', u.nome),
                            'restaurante', jsonb_build_object('nome', r.nome, 'slug', r.slug));
end $$;

create or replace function staff_logout(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  delete from staff_sessoes where token = p_token;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- cozinha ----------
drop function if exists kds_listar(uuid);
create or replace function kds_listar(p_token uuid, p_hash text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; v_setor uuid; v_nome text; v_padrao uuid;
begin
  s := _sessao(p_token, array['cozinha','admin']);
  select id into v_padrao from setores where restaurante_id = s.restaurante_id and padrao;
  if s.papel = 'cozinha' then
    select u.setor_id, st.nome into v_setor, v_nome from usuarios u left join setores st on st.id = u.setor_id where u.id = s.usuario_id;
  end if;
  return _delta(jsonb_build_object('agora', now(),
    'setor', case when v_setor is null then null else jsonb_build_object('id', v_setor, 'nome', v_nome) end,
    'setores', (select count(*) from setores where restaurante_id = s.restaurante_id),
    'limitado', (select _cobranca_nivel(proximo_vencimento, fuso) >= 1 from restaurantes where id = s.restaurante_id),
    'pedidos', coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', p.id, 'numero', p.numero, 'status', p.status, 'criado_em', p.criado_em, 'obs', p.obs,
      'mesa', m.numero, 'cliente', cl.nome, 'setor', st.nome, 'canal', c.canal, 'contato', c.contato,
      'itens', (select coalesce(jsonb_agg(jsonb_build_object(
                  'nome', i.nome, 'variante', i.variante, 'adicionais', i.adicionais, 'qtd', i.qtd, 'obs', i.obs
                ) order by i.ordem), '[]'::jsonb) from pedido_itens i where i.pedido_id = p.id)
    ) order by p.criado_em, p.numero)
    from pedidos p
    join comandas c on c.id = p.comanda_id and c.status = 'aberta'
    join mesas m on m.id = c.mesa_id and m.restaurante_id = s.restaurante_id
    left join clientes cl on cl.id = p.cliente_id
    left join setores st on st.id = p.setor_id
    where p.status in ('novo','preparando','pronto')
      and (v_setor is null or p.setor_id = v_setor or (p.setor_id is null and v_setor = v_padrao))
  ), '[]'::jsonb)), p_hash);
end $$;

create or replace function pedido_status(p_token uuid, p_pedido uuid, p_status text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; v_setor uuid; v_padrao uuid;
begin
  s := _sessao(p_token, array['cozinha','caixa','admin']);
  if p_status not in ('novo','preparando','pronto','entregue','cancelado') then raise exception 'Status inválido'; end if;
  if s.papel = 'cozinha' then
    select setor_id into v_setor from usuarios where id = s.usuario_id;
    select id into v_padrao from setores where restaurante_id = s.restaurante_id and padrao;
  end if;
  update pedidos p set status = p_status, atualizado_em = now(),
         preparando_em = case when p_status = 'novo' then null when p_status = 'preparando' and p.preparando_em is null then now() else p.preparando_em end,
         pronto_em = case when p_status = 'pronto' then now() when p_status in ('novo', 'preparando') then null else p.pronto_em end
   where p.id = p_pedido
     and (v_setor is null or p.setor_id = v_setor or (p.setor_id is null and v_setor = v_padrao))
     and exists (
     select 1 from comandas c join mesas m on m.id = c.mesa_id
      where c.id = p.comanda_id and c.status = 'aberta' and m.restaurante_id = s.restaurante_id);
  if not found then raise exception 'Pedido não encontrado ou conta já encerrada'; end if;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- caixa ----------
drop function if exists caixa_mesas(uuid);
create or replace function caixa_mesas(p_token uuid, p_hash text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['caixa','admin']);
  return _delta(jsonb_build_object(
    'agora', now(),
    'config', (select jsonb_build_object('nome', nome, 'taxa_servico', taxa_servico) from restaurantes where id = s.restaurante_id),
    'mesas', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', m.id, 'numero', m.numero,
        'comanda', case when c.id is null then null else jsonb_build_object(
          'id', c.id, 'aberta_em', c.aberta_em, 'conta_pedida', c.conta_pedida,
          'clientes', (select count(*) from clientes where comanda_id = c.id),
          'pendentes', (select count(*) from pedidos p where p.comanda_id = c.id and p.status in ('novo','preparando')),
          'prontos', (select count(*) from pedidos p where p.comanda_id = c.id and p.status = 'pronto'),
          'totais', _totais(c.id)) end
      ) order by nullif(regexp_replace(m.numero, '\D', '', 'g'), '')::int nulls last, m.numero)
      from mesas m left join comandas c on c.mesa_id = m.id and c.status = 'aberta'
      where m.ativa and m.restaurante_id = s.restaurante_id
    ), '[]'::jsonb)), p_hash);
end $$;

create or replace function caixa_abrir_mesa(p_token uuid, p_mesa uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; c comandas;
begin
  s := _sessao(p_token, array['caixa','admin']);
  if not exists (select 1 from mesas where id = p_mesa and ativa and restaurante_id = s.restaurante_id) then raise exception 'Mesa não encontrada'; end if;
  select * into c from comandas where mesa_id = p_mesa and status = 'aberta';
  if not found then
    insert into comandas (mesa_id, taxa_servico) values (p_mesa, (select taxa_servico from restaurantes where id = s.restaurante_id)) returning * into c;
  end if;
  return jsonb_build_object('comanda_id', c.id);
end $$;

drop function if exists caixa_comanda(uuid, uuid);
create or replace function caixa_comanda(p_token uuid, p_comanda uuid, p_hash text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; c comandas; m mesas;
begin
  s := _sessao(p_token, array['caixa','admin']);
  c := _comanda_do(p_comanda, s.restaurante_id);
  select * into m from mesas where id = c.mesa_id;
  return _delta(jsonb_build_object(
    'agora', now(),
    'comanda', jsonb_build_object('id', c.id, 'status', c.status, 'aberta_em', c.aberta_em, 'encerrada_em', c.encerrada_em,
                                  'conta_pedida', c.conta_pedida, 'mesa', m.numero, 'canal', c.canal, 'contato', c.contato),
    'clientes', _clientes_json(c.id), 'pedidos', _pedidos_json(c.id), 'totais', _totais(c.id),
    'pagamentos', (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'metodo', g.metodo, 'valor', g.valor, 'nome', g.nome, 'em', g.em)
                   order by g.em), '[]'::jsonb) from pagamentos g where g.comanda_id = c.id)), p_hash);
end $$;

create or replace function caixa_ajustar(p_token uuid, p_comanda uuid, p_taxa numeric, p_desconto numeric) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; c comandas;
begin
  s := _sessao(p_token, array['caixa','admin']);
  c := _comanda_do(p_comanda, s.restaurante_id);
  if p_taxa < 0 or p_taxa > 100 then raise exception 'Taxa inválida'; end if;
  if p_desconto < 0 then raise exception 'Desconto inválido'; end if;
  update comandas set taxa_servico = p_taxa, desconto = p_desconto where id = c.id and status = 'aberta';
  if not found then raise exception 'Conta não encontrada ou já encerrada'; end if;
  return _totais(c.id);
end $$;

create or replace function caixa_limpar_aviso(p_token uuid, p_comanda uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; c comandas;
begin
  s := _sessao(p_token, array['caixa','admin']);
  c := _comanda_do(p_comanda, s.restaurante_id);
  update comandas set conta_pedida = false where id = c.id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function caixa_pagar(p_token uuid, p_comanda uuid, p_metodo text, p_valor numeric, p_nome text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; c comandas; v_t jsonb;
begin
  s := _sessao(p_token, array['caixa','admin']);
  c := _comanda_do(p_comanda, s.restaurante_id);
  if p_metodo not in ('dinheiro','credito','debito','pix','outro') then raise exception 'Forma de pagamento inválida'; end if;
  if p_valor is null or p_valor <= 0 then raise exception 'Valor inválido'; end if;
  if c.status <> 'aberta' then raise exception 'Conta não encontrada ou já encerrada'; end if;
  v_t := _totais(c.id);
  if p_valor > (v_t->>'saldo')::numeric + 0.009 then raise exception 'O valor é maior que o saldo da conta'; end if;
  insert into pagamentos (comanda_id, metodo, valor, nome) values (c.id, p_metodo, round(p_valor, 2), nullif(left(trim(coalesce(p_nome, '')), 40), ''));
  return _totais(c.id);
end $$;

create or replace function caixa_desfazer_pagamento(p_token uuid, p_pagamento uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; v_c uuid;
begin
  s := _sessao(p_token, array['caixa','admin']);
  delete from pagamentos g using comandas c, mesas m
   where g.id = p_pagamento and c.id = g.comanda_id and c.status = 'aberta' and m.id = c.mesa_id and m.restaurante_id = s.restaurante_id
   returning g.comanda_id into v_c;
  if v_c is null then raise exception 'Pagamento não encontrado ou conta já encerrada'; end if;
  return _totais(v_c);
end $$;

create or replace function caixa_encerrar(p_token uuid, p_comanda uuid, p_forcar boolean) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; c comandas; v_t jsonb;
begin
  s := _sessao(p_token, array['caixa','admin']);
  c := _comanda_do(p_comanda, s.restaurante_id);
  if c.status <> 'aberta' then raise exception 'Conta não encontrada ou já encerrada'; end if;
  v_t := _totais(c.id);
  if (v_t->>'saldo')::numeric > 0.009 then raise exception 'Ainda há saldo a pagar'; end if;
  if exists (select 1 from pedidos where comanda_id = c.id and status in ('novo','preparando','pronto')) then
    if not coalesce(p_forcar, false) then raise exception 'pedidos_pendentes'; end if;
    update pedidos set status = 'entregue', atualizado_em = now() where comanda_id = c.id and status in ('novo','preparando','pronto');
  end if;
  update comandas set status = 'encerrada', encerrada_em = now(), conta_pedida = false where id = c.id;
  return jsonb_build_object('ok', true, 'totais', v_t);
end $$;

create or replace function caixa_resumo(p_token uuid, p_data date) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; v_fuso text; d date; v_total numeric; v_mesas int;
begin
  s := _sessao(p_token, array['caixa','admin']);
  select fuso into v_fuso from restaurantes where id = s.restaurante_id;
  d := coalesce(p_data, (now() at time zone v_fuso)::date);
  select coalesce(sum(g.valor), 0) into v_total from pagamentos g join comandas c on c.id = g.comanda_id join mesas m on m.id = c.mesa_id
   where m.restaurante_id = s.restaurante_id and (g.em at time zone v_fuso)::date = d;
  select count(*) into v_mesas from comandas c join mesas m on m.id = c.mesa_id
   where m.restaurante_id = s.restaurante_id and c.status = 'encerrada' and (c.encerrada_em at time zone v_fuso)::date = d;
  return jsonb_build_object(
    'data', d, 'total', v_total, 'mesas_encerradas', v_mesas,
    'pedidos', (select count(*) from pedidos p join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
                 where m.restaurante_id = s.restaurante_id and p.status <> 'cancelado' and (p.criado_em at time zone v_fuso)::date = d),
    'por_metodo', (select coalesce(jsonb_object_agg(metodo, t), '{}'::jsonb) from (
        select g.metodo, sum(g.valor) t from pagamentos g join comandas c on c.id = g.comanda_id join mesas m on m.id = c.mesa_id
         where m.restaurante_id = s.restaurante_id and (g.em at time zone v_fuso)::date = d group by g.metodo) q));
end $$;

-- ---------- admin do restaurante ----------
create or replace function admin_mesas(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['admin']);
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', m.id, 'numero', m.numero, 'codigo', m.codigo, 'ativa', m.ativa,
      'aberta', exists (select 1 from comandas c where c.mesa_id = m.id and c.status = 'aberta'))
      order by nullif(regexp_replace(m.numero, '\D', '', 'g'), '')::int nulls last, m.numero)
    from mesas m where m.restaurante_id = s.restaurante_id and m.tipo = 'mesa'), '[]'::jsonb);
end $$;

create or replace function admin_criar_mesas(p_token uuid, p_qtd int) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare s staff_sessoes; v_n int;
begin
  s := _sessao(p_token, array['admin']);
  if p_qtd is null or p_qtd < 1 or p_qtd > 100 then raise exception 'Informe de 1 a 100 mesas'; end if;
  if (select count(*) from mesas where restaurante_id = s.restaurante_id) + p_qtd > 300 then raise exception 'Limite de 300 mesas'; end if;
  select coalesce(max(nullif(regexp_replace(numero, '\D', '', 'g'), '')::int), 0) into v_n from mesas where restaurante_id = s.restaurante_id;
  for i in 1..p_qtd loop
    insert into mesas (restaurante_id, numero, codigo) values (s.restaurante_id, (v_n + i)::text, _novo_codigo());
  end loop;
  return jsonb_build_object('criadas', p_qtd);
end $$;

create or replace function admin_salvar_mesa(p_token uuid, p_id uuid, p_numero text, p_ativa boolean) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare s staff_sessoes; v_num text := left(trim(coalesce(p_numero, '')), 20);
begin
  s := _sessao(p_token, array['admin']);
  if v_num = '' then raise exception 'Informe o número ou nome da mesa'; end if;
  if p_id is null then
    insert into mesas (restaurante_id, numero, codigo, ativa) values (s.restaurante_id, v_num, _novo_codigo(), coalesce(p_ativa, true));
  else
    update mesas set numero = v_num, ativa = coalesce(p_ativa, ativa) where id = p_id and restaurante_id = s.restaurante_id;
    if not found then raise exception 'Mesa não encontrada'; end if;
  end if;
  return jsonb_build_object('ok', true);
exception when unique_violation then
  raise exception 'Já existe uma mesa com esse número';
end $$;

create or replace function admin_apagar_mesa(p_token uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['admin']);
  if exists (select 1 from comandas where mesa_id = p_id) then raise exception 'Esta mesa tem histórico. Desative em vez de apagar.'; end if;
  delete from mesas where id = p_id and restaurante_id = s.restaurante_id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function admin_novo_codigo_mesa(p_token uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare s staff_sessoes; v_cd text := _novo_codigo();
begin
  s := _sessao(p_token, array['admin']);
  update mesas set codigo = v_cd where id = p_id and restaurante_id = s.restaurante_id;
  if not found then raise exception 'Mesa não encontrada'; end if;
  return jsonb_build_object('codigo', v_cd);
end $$;

create or replace function admin_config_get(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['admin']);
  return (select jsonb_build_object('slug', slug, 'nome', nome, 'taxa_servico', taxa_servico,
          'abertura_automatica', abertura_automatica, 'fuso', fuso, 'publicado_em', publicado_em) from restaurantes where id = s.restaurante_id);
end $$;

create or replace function admin_config_set(p_token uuid, p_taxa numeric, p_auto boolean) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['admin']);
  if p_taxa is null or p_taxa < 0 or p_taxa > 30 then raise exception 'Taxa de serviço entre 0 e 30'; end if;
  update restaurantes set taxa_servico = p_taxa, abertura_automatica = coalesce(p_auto, false) where id = s.restaurante_id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function admin_usuarios(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['admin']);
  return _usuarios_json(s.restaurante_id);
end $$;

create or replace function admin_usuario_salvar(p_token uuid, p_id uuid, p_login text, p_nome text, p_papel text, p_senha text, p_ativo boolean) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['admin']);
  return _usuario_salvar(s.restaurante_id, p_id, p_login, p_nome, p_papel, p_senha, p_ativo, s.usuario_id);
end $$;

create or replace function admin_itens(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['admin','caixa']);
  return coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nome', nome, 'esgotado', esgotado, 'setor_id', setor_id) order by nome)
                   from cardapio where restaurante_id = s.restaurante_id), '[]'::jsonb);
end $$;

create or replace function admin_item_esgotado(p_token uuid, p_item text, p_esgotado boolean) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; v_old boolean; v_new boolean := coalesce(p_esgotado, false);
begin
  s := _sessao(p_token, array['admin','caixa']);
  select esgotado into v_old from cardapio where restaurante_id = s.restaurante_id and id = p_item;
  if not found then raise exception 'Item não encontrado'; end if;
  update cardapio set esgotado = v_new where restaurante_id = s.restaurante_id and id = p_item;
  if v_old is distinct from v_new then
    insert into esgotado_log (restaurante_id, item_id, esgotado) values (s.restaurante_id, p_item, v_new);
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- dono da plataforma (Supabase Auth) ----------
create or replace function plataforma_eu() returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform _plataforma();
  return jsonb_build_object('ok', true);
end $$;

create or replace function plataforma_restaurantes() returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform _plataforma();
  return coalesce((select jsonb_agg(jsonb_build_object(
    'id', r.id, 'slug', r.slug, 'nome', r.nome, 'ativo', r.ativo, 'motivo', r.motivo_bloqueio,
    'criado_em', r.criado_em, 'publicado_em', r.publicado_em,
    'mesas', (select count(*) from mesas where restaurante_id = r.id),
    'usuarios', (select count(*) from usuarios where restaurante_id = r.id),
    'abertas', (select count(*) from comandas c join mesas m on m.id = c.mesa_id where m.restaurante_id = r.id and c.status = 'aberta'),
    'pedidos_30d', (select count(*) from pedidos p join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
                     where m.restaurante_id = r.id and p.criado_em > now() - interval '30 days' and p.status <> 'cancelado')
  ) order by r.criado_em desc) from restaurantes r), '[]'::jsonb);
end $$;

create or replace function plataforma_criar_restaurante(p_slug text, p_nome text, p_admin_login text, p_admin_nome text, p_admin_senha text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_slug text := lower(trim(coalesce(p_slug, ''))); v_id uuid;
begin
  perform _plataforma();
  if v_slug !~ '^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])$' then raise exception 'Endereço: 2 a 40 letras minúsculas, números e hífen'; end if;
  if v_slug = any (array['admin','api','assets','static','login','www','app','cardapio','suporte','config','favicon','robots','sitemap','termos','privacidade']) then
    raise exception 'Este endereço é reservado';
  end if;
  if trim(coalesce(p_nome, '')) = '' then raise exception 'Informe o nome do restaurante'; end if;
  insert into restaurantes (slug, nome) values (v_slug, left(trim(p_nome), 80)) returning id into v_id;
  perform _usuario_salvar(v_id, null, p_admin_login, coalesce(nullif(trim(p_admin_nome), ''), 'Administrador'), 'admin', p_admin_senha, true, null);
  return jsonb_build_object('id', v_id, 'slug', v_slug);
exception when unique_violation then
  raise exception 'Já existe um restaurante com esse endereço';
end $$;

create or replace function plataforma_salvar_restaurante(p_id uuid, p_nome text, p_slug text, p_ativo boolean, p_motivo text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_slug text := lower(trim(coalesce(p_slug, '')));
begin
  perform _plataforma();
  if v_slug !~ '^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])$' or v_slug = any (array['admin','api','assets','static','login','www','app','cardapio','suporte','config','favicon','robots','sitemap','termos','privacidade']) then
    raise exception 'Endereço inválido ou reservado';
  end if;
  update restaurantes set nome = left(coalesce(nullif(trim(p_nome), ''), nome), 80), slug = v_slug, ativo = coalesce(p_ativo, ativo),
         motivo_bloqueio = case when coalesce(p_ativo, ativo) then null else nullif(left(trim(coalesce(p_motivo, '')), 200), '') end
   where id = p_id;
  if not found then raise exception 'Restaurante não encontrado'; end if;
  if not coalesce(p_ativo, true) then delete from staff_sessoes where restaurante_id = p_id; end if;
  return jsonb_build_object('ok', true);
exception when unique_violation then
  raise exception 'Já existe um restaurante com esse endereço';
end $$;

create or replace function plataforma_usuarios(p_rest uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform _plataforma();
  return _usuarios_json(p_rest);
end $$;

create or replace function plataforma_usuario_salvar(p_rest uuid, p_id uuid, p_login text, p_nome text, p_papel text, p_senha text, p_ativo boolean) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform _plataforma();
  if not exists (select 1 from restaurantes where id = p_rest) then raise exception 'Restaurante não encontrado'; end if;
  return _usuario_salvar(p_rest, p_id, p_login, p_nome, p_papel, p_senha, p_ativo, null);
end $$;

-- Publica o cardápio (modelo do editor + tabela de preços usada para validar pedidos)
create or replace function plataforma_publicar(p_rest uuid, p_modelo jsonb, p_itens jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_n int; v_old jsonb;
begin
  perform _plataforma();
  if p_modelo is null or jsonb_typeof(p_modelo) <> 'object' or p_itens is null or jsonb_typeof(p_itens) <> 'array' then raise exception 'Cardápio inválido'; end if;
  update restaurantes set cardapio = p_modelo, publicado_em = now() where id = p_rest;
  if not found then raise exception 'Restaurante não encontrado'; end if;
  v_old := (select coalesce(jsonb_object_agg(id, setor_id), '{}'::jsonb) from cardapio where restaurante_id = p_rest and setor_id is not null);
  delete from cardapio where restaurante_id = p_rest;
  insert into cardapio (restaurante_id, id, nome, preco, variantes, adicionais, esgotado, setor_id, janela, promo)
  select p_rest, x.id, x.nome, x.preco, coalesce(x.variantes, '[]'::jsonb), coalesce(x.adicionais, '[]'::jsonb), coalesce(x.esgotado, false), (v_old ->> x.id)::uuid, case when jsonb_typeof(x.janela) = 'object' then x.janela end,
         case when jsonb_typeof(x.promo) = 'object' and (x.promo->>'pct')::int between 1 and 90 and (x.promo->>'ate')::timestamptz is not null then x.promo end
  from jsonb_to_recordset(p_itens) as x(id text, nome text, preco numeric, variantes jsonb, adicionais jsonb, esgotado boolean, janela jsonb, promo jsonb);
  get diagnostics v_n = row_count;
  return jsonb_build_object('itens', v_n);
end $$;

-- ---------- editor de cardápio no painel do restaurante (só admin) ----------
-- O admin lê e publica o cardápio do PRÓPRIO restaurante (vem da sessão, nunca do parâmetro).
create or replace function admin_cardapio_get(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['admin']);
  return (select jsonb_build_object('cardapio', r.cardapio, 'publicado_em', r.publicado_em) from restaurantes r where r.id = s.restaurante_id);
end $$;

create or replace function admin_publicar(p_token uuid, p_modelo jsonb, p_itens jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; v_n int; v_old jsonb;
begin
  s := _sessao(p_token, array['admin']);
  if p_modelo is null or jsonb_typeof(p_modelo) <> 'object' or p_itens is null or jsonb_typeof(p_itens) <> 'array' then raise exception 'Cardápio inválido'; end if;
  update restaurantes set cardapio = p_modelo, publicado_em = now() where id = s.restaurante_id;
  v_old := (select coalesce(jsonb_object_agg(id, setor_id), '{}'::jsonb) from cardapio where restaurante_id = s.restaurante_id and setor_id is not null);
  delete from cardapio where restaurante_id = s.restaurante_id;
  insert into cardapio (restaurante_id, id, nome, preco, variantes, adicionais, esgotado, setor_id, janela, promo)
  select s.restaurante_id, x.id, x.nome, x.preco, coalesce(x.variantes, '[]'::jsonb), coalesce(x.adicionais, '[]'::jsonb), coalesce(x.esgotado, false), (v_old ->> x.id)::uuid, case when jsonb_typeof(x.janela) = 'object' then x.janela end,
         case when jsonb_typeof(x.promo) = 'object' and (x.promo->>'pct')::int between 1 and 90 and (x.promo->>'ate')::timestamptz is not null then x.promo end
  from jsonb_to_recordset(p_itens) as x(id text, nome text, preco numeric, variantes jsonb, adicionais jsonb, esgotado boolean, janela jsonb, promo jsonb);
  get diagnostics v_n = row_count;
  return jsonb_build_object('itens', v_n);
end $$;

-- ---------- garçom: atende as mesas (pedidos, entregas e chamados) ----------
-- Cria os pedidos de uma comanda aberta (mesma regra de preço/variante/adicional para cliente e garçom).
-- Itens de setores diferentes (cozinha, bar...) viram um pedido para cada setor, criados juntos (mesmo "lote").
drop function if exists _criar_pedido(uuid, uuid, jsonb, text);
create or replace function _criar_pedido(p_comanda uuid, p_cliente uuid, p_itens jsonb, p_obs text, p_staff boolean default false) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare c comandas; v_rest uuid; v_fuso text; v_lote uuid := gen_random_uuid(); v_padrao uuid; v_setor uuid; v_key text;
  v_ped uuid; v_num int; v_map jsonb := '{}'::jsonb; v_lista jsonb := '[]'::jsonb; v_obs text;
  v_it jsonb; v_row cardapio; v_pre numeric; v_var text; v_q int; v_adlist jsonb; v_lbl text; v_found jsonb;
begin
  select * into c from comandas where id = p_comanda;
  if c.status <> 'aberta' then raise exception 'conta_encerrada'; end if;
  select m.restaurante_id, r.fuso into v_rest, v_fuso from mesas m join restaurantes r on r.id = m.restaurante_id where m.id = c.mesa_id;
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then raise exception 'Pedido vazio'; end if;
  if jsonb_array_length(p_itens) > 40 then raise exception 'Pedido muito grande'; end if;
  v_obs := nullif(left(trim(coalesce(p_obs, '')), 200), '');
  select id into v_padrao from setores where restaurante_id = v_rest and padrao;

  for v_it in select * from jsonb_array_elements(p_itens) loop
    v_q := coalesce(nullif(v_it->>'q', '')::int, 1);
    if v_q < 1 or v_q > 50 then raise exception 'Quantidade inválida'; end if;
    select * into v_row from cardapio where restaurante_id = v_rest and id = v_it->>'id';
    if not found then raise exception 'Item indisponível. Atualize a página e tente de novo.'; end if;
    if v_row.esgotado then raise exception 'Esgotado: %', v_row.nome; end if;
    if not p_staff and not _na_janela(v_row.janela, v_fuso) then
      raise exception 'Fora do horário: % está disponível %', v_row.nome, _janela_texto(v_row.janela);
    end if;

    v_var := coalesce(v_it->>'v', '');
    if jsonb_array_length(v_row.variantes) > 0 then
      v_pre := null;
      select (x->>'p')::numeric, x->>'l' into v_pre, v_var
        from jsonb_array_elements(v_row.variantes) x where x->>'l' = v_var limit 1;
      if v_pre is null then raise exception 'Opção inválida para %', v_row.nome; end if;
    else
      v_pre := v_row.preco; v_var := null;
    end if;
    if v_pre is null then raise exception 'Item sem preço: %', v_row.nome; end if;
    -- promoção temporária (só no preço base/opção; adicionais não têm desconto). Mesmo arredondamento do site: centavos inteiros.
    if v_row.promo is not null and (v_row.promo->>'ate')::timestamptz > now() and _na_janela(v_row.promo->'janela', v_fuso) then
      v_pre := round(v_pre * (100 - (v_row.promo->>'pct')::int) / 100.0, 2);
    end if;

    v_adlist := '[]'::jsonb;
    for v_lbl in select jsonb_array_elements_text(coalesce(v_it->'a', '[]'::jsonb)) loop
      v_found := null;
      select x into v_found from jsonb_array_elements(v_row.adicionais) x where x->>'l' = v_lbl limit 1;
      if v_found is null then raise exception 'Adicional inválido: %', v_lbl; end if;
      v_pre := v_pre + coalesce((v_found->>'p')::numeric, 0);
      v_adlist := v_adlist || jsonb_build_array(v_found);
    end loop;

    -- pedido do setor deste item (cria na primeira vez)
    v_setor := coalesce(v_row.setor_id, v_padrao);
    v_key := coalesce(v_setor::text, 'sem');
    v_ped := (v_map ->> v_key)::uuid;
    if v_ped is null then
      update restaurantes set seq_pedido = seq_pedido + 1 where id = v_rest returning seq_pedido into v_num;
      insert into pedidos (numero, comanda_id, cliente_id, obs, setor_id, lote)
      values (v_num, c.id, p_cliente, v_obs, v_setor, v_lote) returning id into v_ped;
      v_map := v_map || jsonb_build_object(v_key, v_ped);
      v_lista := v_lista || jsonb_build_array(jsonb_build_object('pedido_id', v_ped, 'numero', v_num,
                   'setor', (select nome from setores where id = v_setor)));
    end if;

    insert into pedido_itens (pedido_id, item_id, nome, variante, adicionais, qtd, preco_unit, obs, origem)
    values (v_ped, v_row.id, v_row.nome, v_var, v_adlist, v_q, v_pre, nullif(left(trim(coalesce(v_it->>'o', '')), 140), ''),
            case when v_it->>'src' = 'sugestao' then 'sugestao' end);
  end loop;
  return jsonb_build_object('pedido_id', (v_lista->0->>'pedido_id')::uuid, 'numero', (v_lista->0->>'numero')::int, 'pedidos', v_lista);
end $$;

create or replace function publico_chamar_garcom(p_cliente_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare cl clientes;
begin
  cl := _cliente(p_cliente_token);
  update comandas set chamados_n = case when chamados_desde is null or chamados_desde < now() - interval '10 minutes' then 1 else chamados_n + 1 end,
                      chamados_desde = case when chamados_desde is null or chamados_desde < now() - interval '10 minutes' then now() else chamados_desde end
   where id = cl.comanda_id and status = 'aberta'
     and (chamados_desde is null or chamados_desde < now() - interval '10 minutes' or chamados_n < 5);
  if not found then raise exception 'Muitos chamados seguidos. Aguarde alguns minutos.'; end if;
  update comandas set chamado_em = coalesce(chamado_em, now()), chamado_por = coalesce(chamado_por, cl.nome) where id = cl.comanda_id and status = 'aberta';
  return jsonb_build_object('ok', true);
end $$;

drop function if exists garcom_mesas(uuid);
create or replace function garcom_mesas(p_token uuid, p_hash text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['garcom','admin']);
  perform _premium(s.restaurante_id);
  return _delta(jsonb_build_object(
    'agora', now(),
    'config', (select jsonb_build_object('nome', nome) from restaurantes where id = s.restaurante_id),
    'mesas', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', m.id, 'numero', m.numero,
        'comanda', case when c.id is null then null else jsonb_build_object(
          'id', c.id, 'aberta_em', c.aberta_em, 'conta_pedida', c.conta_pedida,
          'chamado_em', c.chamado_em, 'chamado_por', c.chamado_por,
          'clientes', (select count(*) from clientes where comanda_id = c.id),
          'pendentes', (select count(*) from pedidos p where p.comanda_id = c.id and p.status in ('novo','preparando')),
          'prontos', (select count(*) from pedidos p where p.comanda_id = c.id and p.status = 'pronto')) end
      ) order by nullif(regexp_replace(m.numero, '\D', '', 'g'), '')::int nulls last, m.numero)
      from mesas m left join comandas c on c.mesa_id = m.id and c.status = 'aberta'
      where m.ativa and m.restaurante_id = s.restaurante_id
    ), '[]'::jsonb)), p_hash);
end $$;

drop function if exists garcom_mesa(uuid, uuid);
create or replace function garcom_mesa(p_token uuid, p_mesa uuid, p_hash text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; m mesas; c comandas;
begin
  s := _sessao(p_token, array['garcom','admin']);
  perform _premium(s.restaurante_id);
  select * into m from mesas where id = p_mesa and ativa and restaurante_id = s.restaurante_id;
  if not found then raise exception 'Mesa não encontrada'; end if;
  select * into c from comandas where mesa_id = m.id and status = 'aberta';
  return _delta(jsonb_build_object(
    'agora', now(),
    'mesa', jsonb_build_object('id', m.id, 'numero', m.numero),
    'comanda', case when c.id is null then null else jsonb_build_object(
      'id', c.id, 'aberta_em', c.aberta_em, 'conta_pedida', c.conta_pedida, 'chamado_em', c.chamado_em, 'chamado_por', c.chamado_por) end,
    'pedidos', case when c.id is null then '[]'::jsonb else _pedidos_json(c.id) end), p_hash);
end $$;

create or replace function garcom_itens(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['garcom','admin']);
  perform _premium(s.restaurante_id);
  return coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nome', nome, 'preco', preco, 'variantes', variantes,
                                                       'adicionais', adicionais, 'esgotado', esgotado) order by nome)
                     from cardapio where restaurante_id = s.restaurante_id), '[]'::jsonb);
end $$;

create or replace function garcom_pedir(p_token uuid, p_mesa uuid, p_itens jsonb, p_obs text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; c comandas; cl clientes; v_nome text; v_res jsonb;
begin
  s := _sessao(p_token, array['garcom','admin']);
  perform _premium(s.restaurante_id);
  if not exists (select 1 from mesas where id = p_mesa and ativa and restaurante_id = s.restaurante_id) then raise exception 'Mesa não encontrada'; end if;
  select * into c from comandas where mesa_id = p_mesa and status = 'aberta';
  if not found then
    insert into comandas (mesa_id, taxa_servico) values (p_mesa, (select taxa_servico from restaurantes where id = s.restaurante_id)) returning * into c;
  end if;
  v_nome := left('Garçom ' || split_part((select nome from usuarios where id = s.usuario_id), ' ', 1), 40);
  select * into cl from clientes where comanda_id = c.id and nome = v_nome order by criado_em limit 1;
  if not found then insert into clientes (comanda_id, nome) values (c.id, v_nome) returning * into cl; end if;
  v_res := _criar_pedido(c.id, cl.id, p_itens, p_obs, true);   -- o garçom pode lançar fora do horário (exceção da cozinha)
  return v_res || jsonb_build_object('comanda_id', c.id);
end $$;

create or replace function garcom_entregar(p_token uuid, p_pedido uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['garcom','admin']);
  perform _premium(s.restaurante_id);
  update pedidos p set status = 'entregue', atualizado_em = now()
   where p.id = p_pedido and p.status = 'pronto' and exists (
     select 1 from comandas c join mesas m on m.id = c.mesa_id
      where c.id = p.comanda_id and c.status = 'aberta' and m.restaurante_id = s.restaurante_id);
  if not found then raise exception 'Pedido não encontrado, já entregue ou conta encerrada'; end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function garcom_atender(p_token uuid, p_comanda uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; c comandas;
begin
  s := _sessao(p_token, array['garcom','admin']);
  perform _premium(s.restaurante_id);
  c := _comanda_do(p_comanda, s.restaurante_id);
  update comandas set chamado_em = null, chamado_por = null where id = c.id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- relatórios do dono (só admin) ----------
-- Números de um período (datas no fuso do restaurante): faturamento = pagamentos recebidos; contas = comandas encerradas.
create or replace function _rel_resumo(p_rest uuid, p_fuso text, p_de date, p_ate date) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_fat numeric; v_contas int; v_perm numeric; v_ped int; v_itens int; v_prep numeric;
begin
  select coalesce(sum(g.valor), 0) into v_fat
    from pagamentos g join comandas c on c.id = g.comanda_id join mesas m on m.id = c.mesa_id
   where m.restaurante_id = p_rest and (g.em at time zone p_fuso)::date between p_de and p_ate;
  select count(*), avg(extract(epoch from (c.encerrada_em - c.aberta_em)) / 60) into v_contas, v_perm
    from comandas c join mesas m on m.id = c.mesa_id
   where m.restaurante_id = p_rest and c.status = 'encerrada' and (c.encerrada_em at time zone p_fuso)::date between p_de and p_ate;
  select count(distinct coalesce(p.lote, p.id)) into v_ped
    from pedidos p join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
   where m.restaurante_id = p_rest and p.status <> 'cancelado' and (p.criado_em at time zone p_fuso)::date between p_de and p_ate;
  select coalesce(sum(i.qtd), 0) into v_itens
    from pedido_itens i join pedidos p on p.id = i.pedido_id join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
   where m.restaurante_id = p_rest and p.status <> 'cancelado' and (p.criado_em at time zone p_fuso)::date between p_de and p_ate;
  select avg(extract(epoch from (p.pronto_em - p.criado_em)) / 60) into v_prep
    from pedidos p join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
   where m.restaurante_id = p_rest and p.status <> 'cancelado' and p.pronto_em is not null and (p.criado_em at time zone p_fuso)::date between p_de and p_ate;
  return jsonb_build_object(
    'faturamento', v_fat, 'contas', v_contas, 'pedidos', v_ped, 'itens', v_itens,
    'sug_itens', (select coalesce(sum(i.qtd), 0) from pedido_itens i join pedidos p on p.id = i.pedido_id join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
                   where i.origem = 'sugestao' and m.restaurante_id = p_rest and p.status <> 'cancelado' and (p.criado_em at time zone p_fuso)::date between p_de and p_ate),
    'sug_receita', (select coalesce(sum(i.qtd * i.preco_unit), 0) from pedido_itens i join pedidos p on p.id = i.pedido_id join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
                   where i.origem = 'sugestao' and m.restaurante_id = p_rest and p.status <> 'cancelado' and (p.criado_em at time zone p_fuso)::date between p_de and p_ate),
    'ticket_medio', case when v_contas > 0 then round(v_fat / v_contas, 2) else null end,
    'permanencia_min', round(v_perm, 0), 'preparo_min', round(v_prep, 1),
    'por_metodo', (select coalesce(jsonb_object_agg(q.metodo, q.t), '{}'::jsonb) from (
        select g.metodo, sum(g.valor) as t
          from pagamentos g join comandas c on c.id = g.comanda_id join mesas m on m.id = c.mesa_id
         where m.restaurante_id = p_rest and (g.em at time zone p_fuso)::date between p_de and p_ate group by g.metodo) q));
end $$;

create or replace function admin_relatorio(p_token uuid, p_de date, p_ate date) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; v_fuso text; v_de date; v_ate date; v_dias int; v_pde date; v_pate date; v_mesas int;
begin
  s := _sessao(p_token, array['admin']);
  perform _premium(s.restaurante_id);
  select fuso into v_fuso from restaurantes where id = s.restaurante_id;
  v_ate := coalesce(p_ate, (now() at time zone v_fuso)::date);
  v_de := coalesce(p_de, v_ate);
  if v_de > v_ate then raise exception 'Período inválido'; end if;
  if v_ate - v_de > 366 then raise exception 'Período muito longo (máximo 1 ano)'; end if;
  v_dias := v_ate - v_de + 1; v_pate := v_de - 1; v_pde := v_pate - (v_dias - 1);
  select count(*) into v_mesas from mesas where restaurante_id = s.restaurante_id and ativa;
  return jsonb_build_object(
    'de', v_de, 'ate', v_ate, 'dias', v_dias, 'anterior_de', v_pde, 'anterior_ate', v_pate, 'mesas_ativas', v_mesas,
    'atual', _rel_resumo(s.restaurante_id, v_fuso, v_de, v_ate),
    'anterior', _rel_resumo(s.restaurante_id, v_fuso, v_pde, v_pate),
    'mais_vendidos', (select coalesce(jsonb_agg(r), '[]'::jsonb) from (
        select i.nome, sum(i.qtd)::int as qtd, sum(i.qtd * i.preco_unit) as receita
          from pedido_itens i join pedidos p on p.id = i.pedido_id join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
         where m.restaurante_id = s.restaurante_id and p.status <> 'cancelado' and (p.criado_em at time zone v_fuso)::date between v_de and v_ate
         group by i.item_id, i.nome order by 2 desc, 1 limit 10) r),
    'menos_vendidos', (select coalesce(jsonb_agg(r), '[]'::jsonb) from (
        select x.nome, coalesce(v.qtd, 0)::int as qtd
          from cardapio x left join (
            select i.item_id, sum(i.qtd) as qtd
              from pedido_itens i join pedidos p on p.id = i.pedido_id join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
             where m.restaurante_id = s.restaurante_id and p.status <> 'cancelado' and (p.criado_em at time zone v_fuso)::date between v_de and v_ate
             group by i.item_id) v on v.item_id = x.id
         where x.restaurante_id = s.restaurante_id order by 2, 1 limit 10) r),
    'por_hora', (select coalesce(jsonb_agg(coalesce(q.n, 0) order by h.h), '[]'::jsonb) from generate_series(0, 23) as h(h) left join (
        select extract(hour from (p.criado_em at time zone v_fuso))::int as hr, count(distinct coalesce(p.lote, p.id)) as n
          from pedidos p join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
         where m.restaurante_id = s.restaurante_id and p.status <> 'cancelado' and (p.criado_em at time zone v_fuso)::date between v_de and v_ate
         group by 1) q on q.hr = h.h),
    'esgotados', (select coalesce(jsonb_agg(r), '[]'::jsonb) from (
        select coalesce(ca.nome, l.item_id) as nome, count(*)::int as vezes
          from esgotado_log l left join cardapio ca on ca.restaurante_id = l.restaurante_id and ca.id = l.item_id
         where l.restaurante_id = s.restaurante_id and l.esgotado and (l.em at time zone v_fuso)::date between v_de and v_ate
         group by 1 order by 2 desc, 1 limit 10) r),
    'uso_3d', (select coalesce(jsonb_agg(r), '[]'::jsonb) from (
        select coalesce(ca.nome, u.item_id) as nome, sum(u.aberturas)::int as aberturas, sum(u.ar)::int as ar
          from uso_3d u left join cardapio ca on ca.restaurante_id = u.restaurante_id and ca.id = u.item_id
         where u.restaurante_id = s.restaurante_id and u.dia between v_de and v_ate
         group by u.item_id, ca.nome order by 2 desc, 3 desc, 1 limit 10) r));
end $$;

-- ---------- assistente de IA (Gemini) para o dono: limite semanal + resumo de dados SEM dados pessoais de clientes ----------
-- A chave do Gemini fica só no Worker (segredo do Cloudflare). O Worker chama estas funções com o token do administrador.
alter table restaurantes add column if not exists ia_limite_semana int not null default 15 check (ia_limite_semana between 0 and 1000);  -- perguntas por semana (0 desliga)
create table if not exists ia_uso (
  restaurante_id uuid not null references restaurantes(id) on delete cascade,
  semana date not null,           -- segunda-feira da semana (no fuso do restaurante)
  qtd int not null default 0,
  primary key (restaurante_id, semana)
);
alter table ia_uso enable row level security;

create or replace function _ia_contexto(p_rest uuid, p_fuso text, p_dias int) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_ate date := (now() at time zone p_fuso)::date; v_de date; v_pate date; v_pde date;
begin
  v_de := v_ate - (p_dias - 1); v_pate := v_de - 1; v_pde := v_pate - (p_dias - 1);
  return jsonb_build_object(
    'periodo', jsonb_build_object('de', v_de, 'ate', v_ate, 'dias', p_dias),
    'resumo', _rel_resumo(p_rest, p_fuso, v_de, v_ate),
    'resumo_periodo_anterior', _rel_resumo(p_rest, p_fuso, v_pde, v_pate),
    'por_canal', (select coalesce(jsonb_agg(r), '[]'::jsonb) from (
        select c.canal, count(distinct c.id)::int as contas, round(sum(g.valor), 2) as faturamento
          from pagamentos g join comandas c on c.id = g.comanda_id join mesas m on m.id = c.mesa_id
         where m.restaurante_id = p_rest and (g.em at time zone p_fuso)::date between v_de and v_ate
         group by c.canal order by 3 desc) r),
    'por_dia_semana', (select coalesce(jsonb_agg(r), '[]'::jsonb) from (
        select (array['domingo','segunda','terça','quarta','quinta','sexta','sábado'])[extract(dow from (g.em at time zone p_fuso))::int + 1] as dia,
               count(distinct c.id)::int as contas, round(sum(g.valor), 2) as faturamento
          from pagamentos g join comandas c on c.id = g.comanda_id join mesas m on m.id = c.mesa_id
         where m.restaurante_id = p_rest and (g.em at time zone p_fuso)::date between v_de and v_ate
         group by extract(dow from (g.em at time zone p_fuso)) order by extract(dow from (g.em at time zone p_fuso))) r),
    'pedidos_por_hora', (select coalesce(jsonb_agg(r), '[]'::jsonb) from (
        select extract(hour from (p.criado_em at time zone p_fuso))::int as hora, count(distinct coalesce(p.lote, p.id))::int as pedidos
          from pedidos p join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
         where m.restaurante_id = p_rest and p.status <> 'cancelado' and (p.criado_em at time zone p_fuso)::date between v_de and v_ate
         group by 1 order by 1) r),
    'itens_vendidos', (select coalesce(jsonb_agg(r), '[]'::jsonb) from (
        select i.nome, sum(i.qtd)::int as qtd, round(sum(i.qtd * i.preco_unit), 2) as receita
          from pedido_itens i join pedidos p on p.id = i.pedido_id join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
         where m.restaurante_id = p_rest and p.status <> 'cancelado' and (p.criado_em at time zone p_fuso)::date between v_de and v_ate
         group by i.item_id, i.nome order by 2 desc, 1 limit 30) r),
    'itens_sem_venda', (select coalesce(jsonb_agg(r), '[]'::jsonb) from (
        select x.nome, x.preco
          from cardapio x
         where x.restaurante_id = p_rest and not exists (
           select 1 from pedido_itens i join pedidos p on p.id = i.pedido_id join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
            where i.item_id = x.id and m.restaurante_id = p_rest and p.status <> 'cancelado' and (p.criado_em at time zone p_fuso)::date between v_de and v_ate)
         order by x.nome limit 20) r),
    'pedidos_juntos', (select coalesce(jsonb_agg(r), '[]'::jsonb) from (
        select a.nome as item_a, b.nome as item_b, count(distinct a.comanda_id)::int as vezes
          from (select i.item_id, i.nome, p.comanda_id from pedido_itens i join pedidos p on p.id = i.pedido_id join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
                 where m.restaurante_id = p_rest and p.status <> 'cancelado' and (p.criado_em at time zone p_fuso)::date between v_de and v_ate) a
          join (select i.item_id, i.nome, p.comanda_id from pedido_itens i join pedidos p on p.id = i.pedido_id join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
                 where m.restaurante_id = p_rest and p.status <> 'cancelado' and (p.criado_em at time zone p_fuso)::date between v_de and v_ate) b
            on b.comanda_id = a.comanda_id and a.item_id < b.item_id
         group by a.nome, b.nome having count(distinct a.comanda_id) >= 2 order by 3 desc limit 12) r),
    'esgotados_no_periodo', (select coalesce(jsonb_agg(r), '[]'::jsonb) from (
        select coalesce(ca.nome, l.item_id) as nome, count(*)::int as vezes
          from esgotado_log l left join cardapio ca on ca.restaurante_id = l.restaurante_id and ca.id = l.item_id
         where l.restaurante_id = p_rest and l.esgotado and (l.em at time zone p_fuso)::date between v_de and v_ate
         group by 1 order by 2 desc limit 10) r),
    'cardapio', (select coalesce(jsonb_agg(r), '[]'::jsonb) from (
        select id, nome, case when jsonb_array_length(variantes) = 0 then preco end as preco,
               case when jsonb_array_length(variantes) > 0 then (select jsonb_agg(jsonb_build_object('opcao', x->>'l', 'preco', (x->>'p')::numeric)) from jsonb_array_elements(variantes) x) end as opcoes,
               esgotado,
               case when promo is not null and (promo->>'ate')::timestamptz > now() then jsonb_build_object('desconto_pct', (promo->>'pct')::int, 'ate', promo->>'ate', 'janela', promo->'janela') end as promocao
          from cardapio where restaurante_id = p_rest order by nome limit 120) r),
    'agora_local', to_char(now() at time zone p_fuso, 'YYYY-MM-DD HH24:MI Dy'));
end $$;

-- consome 1 pergunta da semana (atômico) e devolve o nome do restaurante + os dados; o Worker usa isto antes de chamar o Gemini
create or replace function admin_ia_contexto(p_token uuid, p_dias int default 30) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; r restaurantes; v_sem date; v_qtd int;
begin
  s := _sessao(p_token, array['admin']);
  perform _premium(s.restaurante_id);
  select * into r from restaurantes where id = s.restaurante_id;
  if r.ia_limite_semana <= 0 then raise exception 'O assistente de IA não está ativo neste restaurante. Fale com o suporte.'; end if;
  v_sem := date_trunc('week', now() at time zone r.fuso)::date;
  insert into ia_uso (restaurante_id, semana, qtd) values (r.id, v_sem, 0) on conflict do nothing;
  update ia_uso set qtd = qtd + 1 where restaurante_id = r.id and semana = v_sem and qtd < r.ia_limite_semana returning qtd into v_qtd;
  if v_qtd is null then raise exception 'Você usou as % perguntas desta semana. Elas voltam na segunda-feira.', r.ia_limite_semana; end if;
  return jsonb_build_object('restaurante', r.nome, 'limite', r.ia_limite_semana, 'restante', r.ia_limite_semana - v_qtd,
    'dados', _ia_contexto(r.id, r.fuso, greatest(7, least(coalesce(p_dias, 30), 90))));
end $$;

-- devolve a pergunta quando o Gemini falhou (erro nosso/do Google não gasta o limite do dono)
create or replace function admin_ia_devolver(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; r restaurantes; v_sem date; v_qtd int;
begin
  s := _sessao(p_token, array['admin']);
  select * into r from restaurantes where id = s.restaurante_id;
  v_sem := date_trunc('week', now() at time zone r.fuso)::date;
  update ia_uso set qtd = qtd - 1 where restaurante_id = r.id and semana = v_sem and qtd > 0 returning qtd into v_qtd;
  return jsonb_build_object('limite', r.ia_limite_semana, 'restante', r.ia_limite_semana - coalesce(v_qtd, 0));
end $$;

create or replace function admin_ia_status(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; r restaurantes; v_sem date; v_qtd int;
begin
  s := _sessao(p_token, array['admin']);
  select * into r from restaurantes where id = s.restaurante_id;
  v_sem := date_trunc('week', now() at time zone r.fuso)::date;
  select qtd into v_qtd from ia_uso where restaurante_id = r.id and semana = v_sem;
  return jsonb_build_object('limite', r.ia_limite_semana, 'restante', greatest(0, r.ia_limite_semana - coalesce(v_qtd, 0)), 'renova_em', v_sem + 7);
end $$;

-- ---------- ações propostas pela IA e confirmadas pelo dono (combo, promoção temporária), com desfazer ----------
-- A IA só PROPÕE: nada acontece sem o clique do dono, que chama admin_ia_acao com a própria sessão. Tudo é validado aqui no servidor.
create table if not exists ia_acoes (
  id uuid primary key default gen_random_uuid(),
  restaurante_id uuid not null references restaurantes(id) on delete cascade,
  tipo text not null check (tipo in ('combo', 'promocao')),
  resumo text not null,
  params jsonb not null,
  antes jsonb not null default '{}',     -- o que existia antes (para desfazer)
  criado_em timestamptz not null default now(),
  desfeito_em timestamptz
);
create index if not exists ia_acoes_rest on ia_acoes (restaurante_id, criado_em desc);
alter table ia_acoes enable row level security;

-- troca campos de UM item dentro do modelo do cardápio publicado (restaurantes.cardapio)
create or replace function _modelo_item_set(p_m jsonb, p_id text, p_patch jsonb) returns jsonb
language sql immutable set search_path = public, pg_temp as $$
  select jsonb_set(p_m, '{categories}', coalesce((
    select jsonb_agg(jsonb_set(c, '{items}', coalesce((
        select jsonb_agg(case when i->>'id' = p_id then i || p_patch else i end order by o)
          from jsonb_array_elements(coalesce(c->'items', '[]'::jsonb)) with ordinality t(i, o)), '[]'::jsonb)) order by co)
      from jsonb_array_elements(coalesce(p_m->'categories', '[]'::jsonb)) with ordinality u(c, co)), '[]'::jsonb))
$$;

create or replace function _preco_br(p numeric) returns text
language sql immutable set search_path = public, pg_temp as $$ select replace(to_char(p, 'FM999990.00'), '.', ',') $$;

create or replace function admin_ia_acao(p_token uuid, p_tipo text, p_params jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; r restaurantes; v_ids text[]; v_id text; v_n int; v_nome text; v_preco numeric; v_soma numeric := 0; v_desc text;
  v_setor uuid; v_novo text; v_item jsonb; v_cat int; v_modelo jsonb; v_pct int; v_horas int; v_ate timestamptz; v_jan jsonb; v_promo jsonb;
  v_antes jsonb := '{}'::jsonb; v_res text; v_acao uuid; v_nomes text[] := '{}'; row_c cardapio;
begin
  s := _sessao(p_token, array['admin']);
  perform _premium(s.restaurante_id);
  select * into r from restaurantes where id = s.restaurante_id for update;
  if r.cardapio is null then raise exception 'Publique o cardápio antes.'; end if;
  if p_params is null or jsonb_typeof(p_params) <> 'object' then raise exception 'Ação inválida'; end if;
  v_modelo := r.cardapio;
  v_ids := array(select distinct jsonb_array_elements_text(coalesce(p_params->'itens', '[]'::jsonb)));
  if (select count(*) from ia_acoes where restaurante_id = r.id and criado_em > now() - interval '1 hour') >= 20 then raise exception 'Muitas ações seguidas. Aguarde um pouco.'; end if;

  if p_tipo = 'combo' then
    v_n := coalesce(array_length(v_ids, 1), 0);
    if v_n < 2 or v_n > 6 then raise exception 'Um combo precisa de 2 a 6 itens.'; end if;
    v_nome := left(trim(coalesce(p_params->>'nome', '')), 60);
    if length(v_nome) < 3 then raise exception 'Dê um nome ao combo.'; end if;
    v_preco := round((p_params->>'preco')::numeric, 2);
    if v_preco is null or v_preco <= 0 or v_preco > 9999 then raise exception 'Preço do combo inválido.'; end if;
    if exists (select 1 from cardapio where restaurante_id = r.id and lower(nome) = lower(v_nome)) then raise exception 'Já existe um item chamado "%".', v_nome; end if;
    foreach v_id in array v_ids loop
      select * into row_c from cardapio where restaurante_id = r.id and id = v_id;
      if not found then raise exception 'Item não encontrado no cardápio publicado.'; end if;
      if jsonb_array_length(row_c.variantes) > 0 or row_c.preco is null then raise exception '"%" tem opções de tamanho; use itens de preço único no combo.', row_c.nome; end if;
      if row_c.esgotado then raise exception '"%" está esgotado.', row_c.nome; end if;
      v_soma := v_soma + row_c.preco; v_nomes := v_nomes || row_c.nome;
      if v_setor is null then v_setor := row_c.setor_id; end if;
    end loop;
    if v_preco >= v_soma then raise exception 'O combo precisa custar menos que os itens separados (R$ %).', _preco_br(v_soma); end if;
    v_novo := 'cb-' || substr(md5(gen_random_uuid()::text), 1, 8);
    v_desc := left(nullif(trim(coalesce(p_params->>'descricao', '')), ''), 200);
    v_desc := coalesce(v_desc, 'Inclui: ' || array_to_string(v_nomes, ' + ')) ;
    v_item := jsonb_build_object('id', v_novo, 'name', v_nome, 'description', v_desc, 'price', _preco_br(v_preco), 'image', null, 'model', null, 'modelIos', null,
                                 'pairs', '[]'::jsonb, 'featured', true, 'soldOut', false, 'hidden', false, 'variants', '[]'::jsonb, 'addons', '[]'::jsonb,
                                 'tags', '[]'::jsonb, 'promo', null, 'combo', to_jsonb(v_ids));
    -- categoria "Combos" (cria no topo se não existir)
    select o - 1 into v_cat from jsonb_array_elements(coalesce(v_modelo->'categories', '[]'::jsonb)) with ordinality t(c, o) where lower(trim(c->>'name')) = 'combos' limit 1;
    if v_cat is null then
      v_modelo := jsonb_set(v_modelo, '{categories}', jsonb_build_array(jsonb_build_object('id', 'cat-combos', 'name', 'Combos', 'description', '',
                  'schedule', jsonb_build_object('on', false, 'days', '[]'::jsonb, 'from', '11:00', 'to', '15:00'), 'items', jsonb_build_array(v_item))) || coalesce(v_modelo->'categories', '[]'::jsonb));
    else
      v_modelo := jsonb_set(v_modelo, array['categories', v_cat::text, 'items'], jsonb_build_array(v_item) || coalesce(v_modelo->'categories'->v_cat->'items', '[]'::jsonb));
    end if;
    insert into cardapio (restaurante_id, id, nome, preco, variantes, adicionais, esgotado, setor_id) values (r.id, v_novo, v_nome, v_preco, '[]', '[]', false, v_setor);
    v_antes := jsonb_build_object('item', v_novo);
    v_res := 'Combo "' || v_nome || '" por R$ ' || _preco_br(v_preco) || ' (' || array_to_string(v_nomes, ' + ') || ')';

  elsif p_tipo = 'promocao' then
    v_n := coalesce(array_length(v_ids, 1), 0);
    if v_n < 1 or v_n > 12 then raise exception 'Escolha de 1 a 12 itens para a promoção.'; end if;
    v_pct := (p_params->>'pct')::int;
    if v_pct is null or v_pct < 5 or v_pct > 50 then raise exception 'O desconto deve ficar entre 5%% e 50%%.'; end if;
    v_horas := coalesce((p_params->>'horas')::int, 0);
    if v_horas < 1 or v_horas > 720 then raise exception 'A duração deve ficar entre 1 hora e 30 dias.'; end if;
    v_ate := now() + make_interval(hours => v_horas);
    v_jan := p_params->'janela';
    if v_jan is not null and jsonb_typeof(v_jan) = 'object' then
      if coalesce(v_jan->>'de', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' or coalesce(v_jan->>'ate', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then raise exception 'Horário da promoção inválido.'; end if;
      v_jan := jsonb_build_object('dias', coalesce((select jsonb_agg(distinct d::int order by d::int) from jsonb_array_elements_text(coalesce(v_jan->'dias', '[]'::jsonb)) d where d ~ '^[0-6]$'), '[]'::jsonb),
                                  'de', v_jan->>'de', 'ate', v_jan->>'ate');
    else v_jan := null; end if;
    v_promo := jsonb_build_object('pct', v_pct, 'ate', to_char(v_ate at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'));
    if v_jan is not null then v_promo := v_promo || jsonb_build_object('janela', v_jan); end if;
    foreach v_id in array v_ids loop
      select * into row_c from cardapio where restaurante_id = r.id and id = v_id;
      if not found then raise exception 'Item não encontrado no cardápio publicado.'; end if;
      v_antes := v_antes || jsonb_build_object(v_id, row_c.promo);
      v_nomes := v_nomes || row_c.nome;
      update cardapio set promo = v_promo where restaurante_id = r.id and id = v_id;
      v_modelo := _modelo_item_set(v_modelo, v_id, jsonb_build_object('promo', jsonb_strip_nulls(jsonb_build_object('pct', v_pct, 'ate', v_promo->>'ate', 'w', v_jan))));
    end loop;
    v_res := v_pct || '% de desconto em ' || array_to_string(v_nomes, ', ') || ' até ' || to_char(v_ate at time zone r.fuso, 'DD/MM HH24:MI')
             || case when v_jan is not null then ' (só ' || _janela_texto(v_jan) || ')' else '' end;
  else
    raise exception 'Ação desconhecida';
  end if;

  update restaurantes set cardapio = v_modelo, publicado_em = now() where id = r.id;
  insert into ia_acoes (restaurante_id, tipo, resumo, params, antes) values (r.id, p_tipo, v_res, p_params, v_antes) returning id into v_acao;
  return jsonb_build_object('ok', true, 'id', v_acao, 'resumo', v_res);
end $$;

create or replace function admin_ia_desfazer(p_token uuid, p_acao uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; r restaurantes; a ia_acoes; v_modelo jsonb; k text; v_val jsonb;
begin
  s := _sessao(p_token, array['admin']);
  select * into r from restaurantes where id = s.restaurante_id for update;
  select * into a from ia_acoes where id = p_acao and restaurante_id = r.id;
  if not found then raise exception 'Ação não encontrada.'; end if;
  if a.desfeito_em is not null then raise exception 'Esta ação já foi desfeita.'; end if;
  v_modelo := coalesce(r.cardapio, '{}'::jsonb);
  if a.tipo = 'combo' then
    k := a.antes->>'item';
    delete from cardapio where restaurante_id = r.id and id = k;
    v_modelo := jsonb_set(v_modelo, '{categories}', coalesce((select jsonb_agg(jsonb_set(c, '{items}', coalesce((
        select jsonb_agg(i order by o) from jsonb_array_elements(coalesce(c->'items', '[]'::jsonb)) with ordinality t(i, o) where i->>'id' <> k), '[]'::jsonb)) order by co)
      from jsonb_array_elements(coalesce(v_modelo->'categories', '[]'::jsonb)) with ordinality u(c, co)), '[]'::jsonb));
  else
    for k, v_val in select * from jsonb_each(a.antes) loop
      update cardapio set promo = case when jsonb_typeof(v_val) = 'object' then v_val end where restaurante_id = r.id and id = k;
      v_modelo := _modelo_item_set(v_modelo, k, jsonb_build_object('promo', case when jsonb_typeof(v_val) = 'object'
        then jsonb_strip_nulls(jsonb_build_object('pct', (v_val->>'pct')::int, 'ate', v_val->>'ate', 'w', v_val->'janela')) end));
    end loop;
  end if;
  update restaurantes set cardapio = v_modelo, publicado_em = now() where id = r.id;
  update ia_acoes set desfeito_em = now() where id = a.id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function admin_ia_acoes(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['admin']);
  return coalesce((select jsonb_agg(jsonb_build_object('id', id, 'tipo', tipo, 'resumo', resumo, 'criado_em', criado_em, 'desfeito', desfeito_em is not null,
      'encerrada', tipo = 'promocao' and desfeito_em is null and not exists (select 1 from jsonb_each(q.antes) e join cardapio c on c.restaurante_id = q.restaurante_id and c.id = e.key where c.promo is not null and (c.promo->>'ate')::timestamptz > now()))
      order by criado_em desc) from (select * from ia_acoes where restaurante_id = s.restaurante_id order by criado_em desc limit 10) q), '[]'::jsonb);
end $$;

-- ---------- setores de KDS (admin) ----------
create or replace function admin_setores(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['admin']);
  perform _premium(s.restaurante_id);
  return coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'nome', x.nome, 'padrao', x.padrao,
            'itens', (select count(*) from cardapio c where c.setor_id = x.id),
            'usuarios', (select count(*) from usuarios u where u.setor_id = x.id and u.ativo)) order by x.padrao desc, x.nome)
          from setores x where x.restaurante_id = s.restaurante_id), '[]'::jsonb);
end $$;

create or replace function admin_setor_salvar(p_token uuid, p_id uuid, p_nome text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; v_nome text := left(trim(coalesce(p_nome, '')), 30);
begin
  s := _sessao(p_token, array['admin']);
  perform _premium(s.restaurante_id);
  if v_nome = '' then raise exception 'Informe o nome do setor'; end if;
  if p_id is null then
    if (select count(*) from setores where restaurante_id = s.restaurante_id) >= 10 then raise exception 'Limite de 10 setores'; end if;
    insert into setores (restaurante_id, nome, padrao)
    values (s.restaurante_id, v_nome, not exists (select 1 from setores where restaurante_id = s.restaurante_id));
  else
    update setores set nome = v_nome where id = p_id and restaurante_id = s.restaurante_id;
    if not found then raise exception 'Setor não encontrado'; end if;
  end if;
  return jsonb_build_object('ok', true);
exception when unique_violation then
  raise exception 'Já existe um setor com esse nome';
end $$;

create or replace function admin_setor_padrao(p_token uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['admin']);
  perform _premium(s.restaurante_id);
  if not exists (select 1 from setores where id = p_id and restaurante_id = s.restaurante_id) then raise exception 'Setor não encontrado'; end if;
  update setores set padrao = false where restaurante_id = s.restaurante_id and padrao;
  update setores set padrao = true where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function admin_setor_excluir(p_token uuid, p_id uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; x setores;
begin
  s := _sessao(p_token, array['admin']);
  perform _premium(s.restaurante_id);
  select * into x from setores where id = p_id and restaurante_id = s.restaurante_id;
  if not found then raise exception 'Setor não encontrado'; end if;
  if x.padrao and exists (select 1 from setores where restaurante_id = s.restaurante_id and id <> x.id) then
    raise exception 'Escolha outro setor como padrão antes de excluir este';
  end if;
  delete from setores where id = x.id;   -- itens e usuários do setor ficam sem setor (itens vão para o padrão; usuários passam a ver tudo)
  return jsonb_build_object('ok', true);
end $$;

-- atribui itens do cardápio a setores: [{"id":"item","setor":"uuid" | null}]
create or replace function admin_setor_itens(p_token uuid, p_atribuicoes jsonb) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; a jsonb; v_setor uuid; v_n int := 0;
begin
  s := _sessao(p_token, array['admin']);
  perform _premium(s.restaurante_id);
  if p_atribuicoes is null or jsonb_typeof(p_atribuicoes) <> 'array' then raise exception 'Dados inválidos'; end if;
  for a in select * from jsonb_array_elements(p_atribuicoes) loop
    v_setor := nullif(a->>'setor', '')::uuid;
    if v_setor is not null and not exists (select 1 from setores where id = v_setor and restaurante_id = s.restaurante_id) then
      raise exception 'Setor não encontrado';
    end if;
    update cardapio set setor_id = v_setor where restaurante_id = s.restaurante_id and id = a->>'id';
    v_n := v_n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'itens', v_n);
end $$;

-- define o setor de um usuário de KDS (papel "cozinha"); para os outros papéis o setor é limpo
create or replace function admin_usuario_setor(p_token uuid, p_login text, p_setor uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['admin']);
  perform _premium(s.restaurante_id);
  if p_setor is not null and not exists (select 1 from setores where id = p_setor and restaurante_id = s.restaurante_id) then
    raise exception 'Setor não encontrado';
  end if;
  update usuarios set setor_id = case when papel = 'cozinha' then p_setor else null end
   where restaurante_id = s.restaurante_id and login = lower(trim(coalesce(p_login, '')));
  if not found then raise exception 'Usuário não encontrado'; end if;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- mais pedidos e sugestões (público, só números agregados) ----------
create or replace function _calc_populares(p_rest uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_total int; v_qtd jsonb; v_juntos jsonb; v_ad jsonb;
begin
  select coalesce(sum(i.qtd), 0) into v_total
    from pedido_itens i join pedidos p on p.id = i.pedido_id join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
   where m.restaurante_id = p_rest and p.status <> 'cancelado' and p.criado_em > now() - interval '30 days';
  if v_total < 30 then   -- pouco histórico: não inventa destaque
    return jsonb_build_object('total', v_total, 'qtd', '{}'::jsonb, 'juntos', '{}'::jsonb, 'adicionais', '{}'::jsonb);
  end if;
  with base as (
    select i.item_id, i.qtd, i.adicionais, p.comanda_id
      from pedido_itens i join pedidos p on p.id = i.pedido_id join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
     where m.restaurante_id = p_rest and p.status <> 'cancelado' and p.criado_em > now() - interval '30 days'),
  q as (select item_id, sum(qtd)::int as n from base group by item_id order by 2 desc limit 80),
  pr as (select x.item_id as a, y.item_id as b, count(distinct x.comanda_id) as cnt
           from base x join base y on y.comanda_id = x.comanda_id and y.item_id <> x.item_id
          group by x.item_id, y.item_id having count(distinct x.comanda_id) >= 3),
  rk as (select a, b, cnt, row_number() over (partition by a order by cnt desc, b) as rn from pr),
  j as (select a, jsonb_agg(b order by cnt desc, b) as arr from rk where rn <= 3 group by a),
  ad as (select t.item_id, (array_agg(t.lbl order by t.cnt desc, t.lbl))[1] as top
           from (select b.item_id, e->>'l' as lbl, count(*) as cnt
                   from base b cross join lateral jsonb_array_elements(b.adicionais) e group by b.item_id, e->>'l') t
          group by t.item_id)
  select (select coalesce(jsonb_object_agg(item_id, n), '{}'::jsonb) from q),
         (select coalesce(jsonb_object_agg(a, arr), '{}'::jsonb) from j),
         (select coalesce(jsonb_object_agg(item_id, top), '{}'::jsonb) from ad)
    into v_qtd, v_juntos, v_ad;
  return jsonb_build_object('total', v_total, 'qtd', v_qtd, 'juntos', v_juntos, 'adicionais', v_ad);
end $$;

create or replace function publico_populares(p_slug text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare r restaurantes; v jsonb;
begin
  select * into r from restaurantes where slug = lower(coalesce(p_slug, '')) and ativo;
  if not found or _cobranca_nivel(r.proximo_vencimento, r.fuso) >= 1 then return '{}'::jsonb; end if;
  if r.populares is not null and r.populares_em > now() - interval '1 hour' then return r.populares; end if;
  v := _calc_populares(r.id);
  update restaurantes set populares = v, populares_em = now() where id = r.id;
  return v;
end $$;

-- ---------- cobrança: painel do restaurante (aviso) ----------
create or replace function admin_cobranca(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes; r restaurantes; e jsonb;
begin
  s := _sessao(p_token, array['admin']);
  select * into r from restaurantes where id = s.restaurante_id;
  e := _cobranca_estado(r.proximo_vencimento, r.fuso, r.cancelado_em, r.ativo);
  return jsonb_build_object('situacao', e->>'situacao', 'dias', (e->>'dias')::int, 'vencimento', r.proximo_vencimento);
end $$;

-- ---------- cobrança: dono da plataforma ----------
create or replace function _cobranca_lista(p_vendedor text) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', r.id, 'slug', r.slug, 'nome', r.nome, 'ativo', r.ativo, 'criado_em', r.criado_em,
    'mensalidade', r.mensalidade, 'implantacao', r.implantacao, 'implantacao_paga_em', r.implantacao_paga_em,
    'vencimento', r.proximo_vencimento, 'vendedor', r.vendedor, 'comissao_pct', r.comissao_pct, 'cancelado_em', r.cancelado_em,
    'dias', (x.e->>'dias')::int, 'situacao', x.e->>'situacao',
    'ultimo_pagamento', (select max(g.recebido_em) from pagamentos_plano g where g.restaurante_id = r.id and g.tipo = 'mensalidade' and not g.estornado),
    'pedidos_30d', (select count(distinct coalesce(p.lote, p.id)) from pedidos p join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id
                     where m.restaurante_id = r.id and p.criado_em > now() - interval '30 days' and p.status <> 'cancelado'),
    'vendas_30d', (select coalesce(sum(g.valor), 0) from pagamentos g join comandas c on c.id = g.comanda_id join mesas m on m.id = c.mesa_id
                    where m.restaurante_id = r.id and g.em > now() - interval '30 days'),
    'ultima_atividade', (select max(p.criado_em) from pedidos p join comandas c on c.id = p.comanda_id join mesas m on m.id = c.mesa_id where m.restaurante_id = r.id)
  ) order by r.criado_em), '[]'::jsonb)
  from restaurantes r cross join lateral (select _cobranca_estado(r.proximo_vencimento, r.fuso, r.cancelado_em, r.ativo) as e) x
  where p_vendedor is null or lower(coalesce(r.vendedor, '')) = lower(p_vendedor)
$$;

create or replace function plataforma_cobranca() returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform _plataforma();
  return jsonb_build_object('agora', now(), 'restaurantes', _cobranca_lista(null));
end $$;

create or replace function plataforma_cobranca_salvar(p_rest uuid, p_mensalidade numeric, p_implantacao numeric, p_vencimento date,
                                                     p_vendedor text, p_comissao numeric, p_cancelado date) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform _plataforma();
  if p_mensalidade is null or p_mensalidade < 0 or p_mensalidade > 100000 then raise exception 'Mensalidade inválida'; end if;
  if p_implantacao is null or p_implantacao < 0 or p_implantacao > 100000 then raise exception 'Implantação inválida'; end if;
  if p_comissao is null or p_comissao < 0 or p_comissao > 100 then raise exception 'Comissão inválida'; end if;
  update restaurantes set mensalidade = round(p_mensalidade, 2), implantacao = round(p_implantacao, 2), proximo_vencimento = p_vencimento,
         vendedor = nullif(left(trim(coalesce(p_vendedor, '')), 60), ''), comissao_pct = p_comissao, cancelado_em = p_cancelado
   where id = p_rest;
  if not found then raise exception 'Restaurante não encontrado'; end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function plataforma_pagamento_registrar(p_rest uuid, p_tipo text, p_valor numeric, p_tarifa numeric, p_recebido_em date, p_obs text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare r restaurantes; v_data date; v_venc date;
begin
  perform _plataforma();
  if p_tipo not in ('mensalidade','implantacao') then raise exception 'Tipo inválido'; end if;
  if p_valor is null or p_valor <= 0 or p_valor > 100000 then raise exception 'Valor inválido'; end if;
  if p_tarifa is null or p_tarifa < 0 or p_tarifa > p_valor then raise exception 'Tarifa inválida'; end if;
  select * into r from restaurantes where id = p_rest;
  if not found then raise exception 'Restaurante não encontrado'; end if;
  v_data := coalesce(p_recebido_em, (now() at time zone r.fuso)::date);
  insert into pagamentos_plano (restaurante_id, tipo, valor, tarifa, comissao_pct, recebido_em, obs)
  values (r.id, p_tipo, round(p_valor, 2), round(p_tarifa, 2), case when p_tipo = 'mensalidade' then r.comissao_pct else 0 end, v_data,
          nullif(left(trim(coalesce(p_obs, '')), 200), ''));
  if p_tipo = 'mensalidade' then
    -- cada mensalidade paga adianta o vencimento em 1 mês; sem vencimento configurado, o ciclo começa na data do pagamento
    v_venc := (coalesce(r.proximo_vencimento, v_data) + interval '1 month')::date;
    update restaurantes set proximo_vencimento = v_venc where id = r.id;
  else
    update restaurantes set implantacao_paga_em = v_data where id = r.id;
    v_venc := r.proximo_vencimento;
  end if;
  return jsonb_build_object('ok', true, 'vencimento', v_venc);
end $$;

create or replace function plataforma_pagamentos(p_rest uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform _plataforma();
  return coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'tipo', g.tipo, 'valor', g.valor, 'tarifa', g.tarifa, 'recebido_em', g.recebido_em,
                                                        'obs', g.obs, 'estornado', g.estornado) order by g.recebido_em desc, g.id desc)
                     from (select * from pagamentos_plano where restaurante_id = p_rest order by recebido_em desc, id desc limit 24) g), '[]'::jsonb);
end $$;

create or replace function plataforma_pagamento_estornar(p_id bigint) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g pagamentos_plano;
begin
  perform _plataforma();
  select * into g from pagamentos_plano where id = p_id and not estornado;
  if not found then raise exception 'Pagamento não encontrado ou já estornado'; end if;
  update pagamentos_plano set estornado = true where id = g.id;
  if g.tipo = 'mensalidade' then
    update restaurantes set proximo_vencimento = (proximo_vencimento - interval '1 month')::date where id = g.restaurante_id and proximo_vencimento is not null;
  else
    update restaurantes set implantacao_paga_em = null where id = g.restaurante_id;
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- comissões de um mês (por data de recebimento): base = valor - tarifa; comissão = base x % do vendedor
create or replace function _comissoes_linhas(p_ini date, p_vendedor text) returns jsonb
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(jsonb_agg(l order by l->>'vendedor', l->>'nome'), '[]'::jsonb) from (
    select jsonb_build_object('restaurante_id', r.id, 'nome', r.nome, 'vendedor', coalesce(r.vendedor, ''),
             'pagamentos', count(*), 'bruto', sum(g.valor), 'tarifas', sum(g.tarifa), 'base', sum(g.valor - g.tarifa),
             'comissao', sum(round((g.valor - g.tarifa) * g.comissao_pct / 100, 2))) as l
      from pagamentos_plano g join restaurantes r on r.id = g.restaurante_id
     where g.tipo = 'mensalidade' and not g.estornado and g.recebido_em >= p_ini and g.recebido_em < (p_ini + interval '1 month')::date
       and (p_vendedor is null or lower(coalesce(r.vendedor, '')) = lower(p_vendedor))
     group by r.id, r.nome, r.vendedor) q
$$;

create or replace function plataforma_comissoes(p_mes date) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_ini date := date_trunc('month', coalesce(p_mes, current_date))::date;
begin
  perform _plataforma();
  return jsonb_build_object('mes', v_ini, 'linhas', _comissoes_linhas(v_ini, null),
    'implantacoes', coalesce((select sum(g.valor - g.tarifa) from pagamentos_plano g
       where g.tipo = 'implantacao' and not g.estornado and g.recebido_em >= v_ini and g.recebido_em < (v_ini + interval '1 month')::date), 0));
end $$;

-- ---------- vendedor: leitura apenas (só os restaurantes dele; sem a parte do titular) ----------
create or replace function _vendedor() returns text
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_nome text;
begin
  select nome into v_nome from plataforma_vendedores where user_id = auth.uid();
  if v_nome is null then raise exception 'sem_permissao'; end if;
  return v_nome;
end $$;

create or replace function vendedor_eu() returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  return jsonb_build_object('nome', _vendedor());
end $$;

create or replace function vendedor_cobranca() returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v text := _vendedor();
begin
  return jsonb_build_object('agora', now(), 'vendedor', v, 'restaurantes', _cobranca_lista(v));
end $$;

create or replace function vendedor_comissoes(p_mes date) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v text := _vendedor(); v_ini date := date_trunc('month', coalesce(p_mes, current_date))::date;
begin
  return jsonb_build_object('mes', v_ini, 'vendedor', v, 'linhas', _comissoes_linhas(v_ini, v));
end $$;

-- o dono cadastra o acesso do vendedor (o usuário e a senha são criados em Authentication > Users do Supabase)
create or replace function plataforma_vendedores() returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform _plataforma();
  return coalesce((select jsonb_agg(jsonb_build_object('user_id', v.user_id, 'nome', v.nome, 'email', v.email,
            'restaurantes', (select count(*) from restaurantes r where lower(coalesce(r.vendedor, '')) = lower(v.nome))) order by v.nome)
          from plataforma_vendedores v), '[]'::jsonb);
end $$;

create or replace function plataforma_vendedor_salvar(p_email text, p_nome text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_id uuid; v_nome text := left(trim(coalesce(p_nome, '')), 60);
begin
  perform _plataforma();
  if v_nome = '' then raise exception 'Informe o nome do vendedor (igual ao campo Vendedor dos restaurantes)'; end if;
  select id into v_id from auth.users where lower(email) = lower(trim(coalesce(p_email, '')));
  if v_id is null then raise exception 'Usuário não encontrado. Crie antes em Authentication > Users do Supabase.'; end if;
  if exists (select 1 from plataforma_admins where user_id = v_id) then raise exception 'Este usuário já é administrador da plataforma'; end if;
  insert into plataforma_vendedores (user_id, nome, email) values (v_id, v_nome, lower(trim(p_email)))
  on conflict (user_id) do update set nome = excluded.nome, email = excluded.email;
  return jsonb_build_object('ok', true);
exception when unique_violation then
  raise exception 'Já existe um vendedor com esse nome';
end $$;

create or replace function plataforma_vendedor_excluir(p_user uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform _plataforma();
  delete from plataforma_vendedores where user_id = p_user;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- termos de uso: aceite do administrador do restaurante ----------
create or replace function admin_termos_status(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['admin']);
  return jsonb_build_object('versao', _termos_versao(),
    'aceito', exists (select 1 from aceites_termos where usuario_id = s.usuario_id and versao = _termos_versao()));
end $$;

create or replace function admin_termos_aceitar(p_token uuid, p_versao text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['admin']);
  if p_versao is distinct from _termos_versao() then raise exception 'Os termos foram atualizados. Recarregue a página.'; end if;
  insert into aceites_termos (usuario_id, versao) values (s.usuario_id, p_versao) on conflict do nothing;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- limpeza de dados antigos ----------
-- Contas encerradas com mais de N meses (com clientes, pedidos e pagamentos delas), registros de esgotado, sessões vencidas e falhas de login.
-- Os pagamentos de mensalidade (cobrança do Menu Azul) NUNCA são apagados.
create or replace function _limpeza_dados(p_meses_contas int default 24, p_meses_log int default 6) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_c int; v_e int; v_s int; v_f int;
begin
  delete from comandas where status = 'encerrada' and encerrada_em < now() - make_interval(months => greatest(p_meses_contas, 3));
  get diagnostics v_c = row_count;
  delete from esgotado_log where em < now() - make_interval(months => greatest(p_meses_log, 1));
  get diagnostics v_e = row_count;
  delete from staff_sessoes where expira_em < now() - interval '7 days';
  get diagnostics v_s = row_count;
  delete from login_falhas where em < now() - interval '1 day';
  get diagnostics v_f = row_count;
  return jsonb_build_object('contas', v_c, 'esgotados', v_e, 'sessoes', v_s, 'falhas_login', v_f);
end $$;

create or replace function plataforma_limpeza(p_meses_contas int default 24) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform _plataforma();
  return _limpeza_dados(p_meses_contas, 6);
end $$;

-- agenda a limpeza toda semana (domingo, 5h UTC) quando a extensão pg_cron estiver ativada (Database > Extensions)
do $cron$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'menuazul-limpeza';
    perform cron.schedule('menuazul-limpeza', '0 5 * * 0', 'select public._limpeza_dados()');
  end if;
exception when others then
  raise notice 'pg_cron não configurado: %', sqlerrm;
end
$cron$;

-- Caminho de foto aceito no envio pelo painel: <slug de restaurante ativo>/<hash 12 hex>.<imagem>
create or replace function _foto_ok(p_nome text) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(p_nome ~ '^[a-z0-9][a-z0-9-]*/[0-9a-f]{12}\.(webp|jpe?g|png|gif|avif)$', false)
    and exists (select 1 from restaurantes r where r.ativo and r.slug = split_part(p_nome, '/', 1));
$$;

-- Caminho de modelo 3D aceito no envio pelo painel (bucket "modelos"): <slug de restaurante ativo>/<hash 12 hex>.glb|usdz
create or replace function _modelo_ok(p_nome text) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(p_nome ~ '^[a-z0-9][a-z0-9-]*/[0-9a-f]{12}\.(glb|usdz)$', false)
    and exists (select 1 from restaurantes r where r.ativo and r.slug = split_part(p_nome, '/', 1));
$$;

-- ---------- uso do 3D/AR: contador por prato e por dia (agregado, sem dados do cliente) ----------
create table if not exists uso_3d (
  restaurante_id uuid not null references restaurantes(id) on delete cascade,
  item_id text not null,
  dia date not null,
  aberturas int not null default 0,
  ar int not null default 0,
  primary key (restaurante_id, item_id, dia)
);

-- o cardápio chama esta função quando o cliente abre o 3D ('abrir') ou toca em "Ver na sua mesa" ('ar'); ignora em silêncio o que não bate
create or replace function publico_3d_evento(p_slug text, p_item text, p_tipo text) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare r restaurantes;
begin
  if p_tipo is null or p_tipo not in ('abrir', 'ar') then return; end if;
  select * into r from restaurantes where slug = lower(coalesce(p_slug, '')) and ativo;
  if not found then return; end if;
  if not exists (select 1 from cardapio where restaurante_id = r.id and id = p_item) then return; end if;
  insert into uso_3d (restaurante_id, item_id, dia, aberturas, ar)
  values (r.id, p_item, (now() at time zone r.fuso)::date, (p_tipo = 'abrir')::int, (p_tipo = 'ar')::int)
  on conflict (restaurante_id, item_id, dia) do update
    set aberturas = uso_3d.aberturas + excluded.aberturas, ar = uso_3d.ar + excluded.ar;
end $$;


-- ---------- delivery e retirada (pedido pelo cardápio público, sem mesa) ----------
-- preço digitado no editor ("5,00", "R$ 5.50", "1.200,00") -> número; texto inválido vale 0
create or replace function _preco_txt(p text) returns numeric
language plpgsql immutable set search_path = public, pg_temp as $$
declare s text := regexp_replace(coalesce(p, ''), '^\s*R\$\s*|\s', '', 'gi');
begin
  if s = '' or s !~ '^\d[\d.,]*$' then return 0; end if;
  if position(',' in s) > 0 then s := replace(replace(s, '.', ''), ',', '.'); end if;
  return greatest(s::numeric, 0);
exception when others then return 0;
end $$;

-- a mesa virtual de cada canal (criada na primeira vez; fica oculta do salão porque ativa = false)
create or replace function _mesa_virtual(p_rest uuid, p_canal text) returns uuid
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_id uuid;
begin
  select id into v_id from mesas where restaurante_id = p_rest and tipo = p_canal;
  if v_id is null then
    insert into mesas (restaurante_id, numero, codigo, ativa, tipo) values (p_rest, '~' || p_canal, _novo_codigo(), false, p_canal)
    on conflict (restaurante_id, numero) do nothing;
    select id into v_id from mesas where restaurante_id = p_rest and tipo = p_canal;
  end if;
  return v_id;
end $$;

-- O restaurante liga "Receber pedidos de delivery/retirada no sistema" no editor. Taxa de entrega, pedido mínimo, formas de pagamento
-- e os tipos aceitos vêm do cardápio publicado (nunca do navegador do cliente).
create or replace function publico_pedir_delivery(p_slug text, p_canal text, p_nome text, p_tel text, p_endereco text, p_pagto text, p_troco text,
                                                  p_itens jsonb, p_obs text default null) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare r restaurantes; o jsonb; v_nome text := left(trim(coalesce(p_nome, '')), 40); v_tel text := regexp_replace(coalesce(p_tel, ''), '\D', '', 'g');
  v_end text := left(trim(coalesce(p_endereco, '')), 200); v_pag text := left(trim(coalesce(p_pagto, '')), 40); v_troco text := left(trim(coalesce(p_troco, '')), 20);
  v_fee numeric := 0; v_min numeric; v_pays text[]; c comandas; cl clientes; v_res jsonb; v_sub numeric;
begin
  r := _rest_publico(p_slug);
  o := coalesce(r.cardapio -> 'options', '{}'::jsonb);
  if coalesce(o ->> 'entregaSistema', '') <> 'true' then raise exception 'Este restaurante ainda não recebe pedidos por aqui.'; end if;
  if p_canal is null or p_canal not in ('delivery', 'retirada') then raise exception 'Escolha entrega ou retirada'; end if;
  if p_canal = 'delivery' and coalesce(o ->> 'typeDelivery', 'true') = 'false' then raise exception 'Este restaurante não faz entregas.'; end if;
  if p_canal = 'retirada' and coalesce(o ->> 'typePickup', 'true') = 'false' then raise exception 'Este restaurante não tem retirada no local.'; end if;
  if v_nome = '' then raise exception 'Informe seu nome'; end if;
  if length(v_tel) < 10 or length(v_tel) > 13 then raise exception 'Informe o telefone com DDD'; end if;
  if p_canal = 'delivery' then
    if length(v_end) < 8 then raise exception 'Informe o endereço de entrega'; end if;
    v_fee := _preco_txt(o ->> 'deliveryFee');
  else v_end := null; end if;
  v_pays := array(select lower(trim(x)) from unnest(string_to_array(coalesce(o ->> 'payments', ''), ',')) x where trim(x) <> '');
  if coalesce(array_length(v_pays, 1), 0) > 0 and lower(v_pag) <> all (v_pays) then raise exception 'Escolha a forma de pagamento'; end if;
  v_min := _preco_txt(o ->> 'minOrder');
  -- contra abuso: poucos pedidos por telefone e um teto por restaurante
  if (select count(*) from comandas c2 join mesas m2 on m2.id = c2.mesa_id
       where m2.restaurante_id = r.id and c2.canal <> 'mesa' and c2.contato ->> 'tel' = v_tel and c2.aberta_em > now() - interval '30 minutes') >= 3 then
    raise exception 'Você já enviou pedidos há pouco. Aguarde ou chame o restaurante.';
  end if;
  if (select count(*) from comandas c2 join mesas m2 on m2.id = c2.mesa_id
       where m2.restaurante_id = r.id and c2.canal <> 'mesa' and c2.aberta_em > now() - interval '10 minutes') >= 40 then
    raise exception 'Muitos pedidos no momento. Tente de novo em instantes.';
  end if;

  insert into comandas (mesa_id, canal, taxa_servico, taxa_entrega, contato)
  values (_mesa_virtual(r.id, p_canal), p_canal, 0, v_fee,
          jsonb_build_object('nome', v_nome, 'tel', v_tel, 'endereco', v_end, 'pagamento', nullif(v_pag, ''), 'troco', nullif(v_troco, '')))
  returning * into c;
  insert into clientes (comanda_id, nome) values (c.id, v_nome) returning * into cl;
  v_res := _criar_pedido(c.id, cl.id, p_itens, p_obs);
  v_sub := (_totais(c.id) ->> 'subtotal')::numeric;
  if v_min > 0 and v_sub < v_min then raise exception 'Pedido mínimo: R$ %', replace(to_char(v_min, 'FM999990D00'), '.', ','); end if;
  return jsonb_build_object('cliente_token', cl.token, 'numero', v_res -> 'numero', 'pedidos', v_res -> 'pedidos', 'totais', _totais(c.id), 'canal', p_canal);
end $$;

-- caixa: pedidos de delivery e retirada em aberto
create or replace function caixa_delivery(p_token uuid, p_hash text default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s staff_sessoes;
begin
  s := _sessao(p_token, array['caixa','admin']);
  return _delta(jsonb_build_object('agora', now(), 'pedidos', coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', c.id, 'canal', c.canal, 'aberta_em', c.aberta_em, 'contato', c.contato,
      'pendentes', (select count(*) from pedidos p where p.comanda_id = c.id and p.status in ('novo','preparando')),
      'prontos', (select count(*) from pedidos p where p.comanda_id = c.id and p.status = 'pronto'),
      'numeros', (select coalesce(jsonb_agg(p.numero order by p.numero), '[]'::jsonb) from pedidos p where p.comanda_id = c.id and p.status <> 'cancelado'),
      'totais', _totais(c.id)) order by c.aberta_em)
    from comandas c join mesas m on m.id = c.mesa_id
    where m.restaurante_id = s.restaurante_id and c.status = 'aberta' and c.canal <> 'mesa'), '[]'::jsonb)), p_hash);
end $$;

-- ---------- permissões ----------
alter table plataforma_admins enable row level security;
alter table restaurantes enable row level security;
alter table usuarios enable row level security;
alter table staff_sessoes enable row level security;
alter table login_falhas enable row level security;
alter table mesas enable row level security;
alter table cardapio enable row level security;
alter table esgotado_log enable row level security;
alter table comandas enable row level security;
alter table clientes enable row level security;
alter table pedidos enable row level security;
alter table pedido_itens enable row level security;
alter table pagamentos enable row level security;
alter table uso_3d enable row level security;

revoke all on all tables in schema public from public, anon, authenticated;
revoke all on all sequences in schema public from public, anon, authenticated;
revoke all on all functions in schema public from public, anon, authenticated;

grant execute on function
  publico_restaurante(text), publico_cardapio(text), publico_info(text, text), publico_entrar(text, text, text),
  publico_estado(uuid, text), publico_pedir(uuid, jsonb, text), publico_cancelar(uuid, uuid), publico_pedir_conta(uuid),
  staff_login(text, text, text), staff_logout(uuid),
  kds_listar(uuid, text), pedido_status(uuid, uuid, text),
  caixa_mesas(uuid, text), caixa_abrir_mesa(uuid, uuid), caixa_comanda(uuid, uuid, text), caixa_ajustar(uuid, uuid, numeric, numeric),
  caixa_limpar_aviso(uuid, uuid), caixa_pagar(uuid, uuid, text, numeric, text), caixa_desfazer_pagamento(uuid, uuid),
  caixa_encerrar(uuid, uuid, boolean), caixa_resumo(uuid, date),
  admin_mesas(uuid), admin_criar_mesas(uuid, int), admin_salvar_mesa(uuid, uuid, text, boolean), admin_apagar_mesa(uuid, uuid),
  admin_novo_codigo_mesa(uuid, uuid), admin_config_get(uuid), admin_config_set(uuid, numeric, boolean),
  admin_usuarios(uuid), admin_usuario_salvar(uuid, uuid, text, text, text, text, boolean),
  admin_itens(uuid), admin_item_esgotado(uuid, text, boolean), admin_cardapio_get(uuid), admin_publicar(uuid, jsonb, jsonb), admin_relatorio(uuid, date, date), admin_cobranca(uuid), admin_ia_contexto(uuid, int), admin_ia_devolver(uuid), admin_ia_status(uuid), admin_ia_acao(uuid, text, jsonb), admin_ia_desfazer(uuid, uuid), admin_ia_acoes(uuid), admin_termos_status(uuid), admin_termos_aceitar(uuid, text), _foto_ok(text), _modelo_ok(text), publico_3d_evento(text, text, text),
  publico_chamar_garcom(uuid), publico_populares(text), publico_pedir_delivery(text, text, text, text, text, text, text, jsonb, text), caixa_delivery(uuid, text), admin_setores(uuid), admin_setor_salvar(uuid, uuid, text), admin_setor_padrao(uuid, uuid), admin_setor_excluir(uuid, uuid), admin_setor_itens(uuid, jsonb), admin_usuario_setor(uuid, text, uuid), garcom_mesas(uuid, text), garcom_mesa(uuid, uuid, text), garcom_itens(uuid), garcom_pedir(uuid, uuid, jsonb, text), garcom_entregar(uuid, uuid), garcom_atender(uuid, uuid)
to anon, authenticated;

grant execute on function
  plataforma_eu(), plataforma_restaurantes(), plataforma_criar_restaurante(text, text, text, text, text),
  plataforma_salvar_restaurante(uuid, text, text, boolean, text), plataforma_usuarios(uuid),
  plataforma_usuario_salvar(uuid, uuid, text, text, text, text, boolean), plataforma_publicar(uuid, jsonb, jsonb),
  plataforma_cobranca(), plataforma_cobranca_salvar(uuid, numeric, numeric, date, text, numeric, date),
  plataforma_pagamento_registrar(uuid, text, numeric, numeric, date, text), plataforma_pagamentos(uuid),
  plataforma_pagamento_estornar(bigint), plataforma_comissoes(date),
  plataforma_vendedores(), plataforma_vendedor_salvar(text, text), plataforma_vendedor_excluir(uuid), plataforma_limpeza(int),
  vendedor_eu(), vendedor_cobranca(), vendedor_comissoes(date)
to authenticated;

-- ---------- fotos (Supabase Storage): qualquer um lê; o dono envia/altera; o painel do restaurante só ENVIA fotos novas (nome = hash, sem sobrescrever) ----------
do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'storage') then
    execute $q$insert into storage.buckets (id, name, public, file_size_limit) values ('cardapios', 'cardapios', true, 5242880) on conflict (id) do update set public = true, file_size_limit = 5242880$q$;
    execute 'drop policy if exists "cardapios_envio_painel" on storage.objects';
    execute $q$create policy "cardapios_envio_painel" on storage.objects for insert to anon, authenticated
      with check (bucket_id = 'cardapios' and public._foto_ok(name))$q$;
    execute 'drop policy if exists "cardapios_escrita" on storage.objects';
    execute $q$create policy "cardapios_escrita" on storage.objects for all to authenticated
      using (bucket_id = 'cardapios' and exists (select 1 from public.plataforma_admins where user_id = auth.uid()))
      with check (bucket_id = 'cardapios' and exists (select 1 from public.plataforma_admins where user_id = auth.uid()))$q$;
    -- modelos 3D (.glb/.usdz): bucket próprio, até 20 MB, mesmas regras das fotos
    execute $q$insert into storage.buckets (id, name, public, file_size_limit) values ('modelos', 'modelos', true, 20971520) on conflict (id) do update set public = true, file_size_limit = 20971520$q$;
    execute 'drop policy if exists "modelos_envio_painel" on storage.objects';
    execute $q$create policy "modelos_envio_painel" on storage.objects for insert to anon, authenticated
      with check (bucket_id = 'modelos' and public._modelo_ok(name))$q$;
    execute 'drop policy if exists "modelos_escrita" on storage.objects';
    execute $q$create policy "modelos_escrita" on storage.objects for all to authenticated
      using (bucket_id = 'modelos' and exists (select 1 from public.plataforma_admins where user_id = auth.uid()))
      with check (bucket_id = 'modelos' and exists (select 1 from public.plataforma_admins where user_id = auth.uid()))$q$;
  end if;
end $$;

-- ---------- seu acesso de dono ----------
-- 1) Supabase > Authentication > Users > Add user (e-mail + senha, marque "Auto Confirm").
-- 2) Rode (troque o e-mail):
--    insert into plataforma_admins (user_id) select id from auth.users where email = 'voce@exemplo.com' on conflict do nothing;
