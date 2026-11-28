-- =====================================================================
--  AERO MC — Banco de dados da loja (Supabase)
--  Cole TUDO isto no Supabase > SQL Editor > New query > Run.
--  Pode rodar de novo sem perder pedidos (só recria as funções).
-- =====================================================================

-- ---------- TABELAS ----------
create table if not exists public.admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);

create table if not exists public.config (
  id           int primary key default 1 check (id = 1),
  ip           text not null default 'jogar.aeromc.com.br',
  online       int  not null default 0,
  discord_url  text not null default 'https://discord.com',
  pix_chave    text not null default '26244459865',
  pix_nome     text not null default 'Tabata Regina Ondei',
  pix_cidade   text not null default 'SAO PAULO',
  meta_valor   numeric(10,2) not null default 150,
  meta_extra   numeric(10,2) not null default 0,   -- ajuste manual somado à meta
  marcos       jsonb not null default '[[25,"Kit Construtor para todos","Todo jogador online recebe um Kit Construtor grátis."],[50,"Drop no spawn","Chuva de itens raros no spawn durante 10 minutos."],[100,"Evento + sorteio","Evento especial e sorteio de um VIP Cosmos entre os jogadores."]]',
  promo_nome   text not null default 'Black Aero',
  promo_texto  text not null default 'Até 30% OFF em combos e itens selecionados',
  promo_fim    timestamptz not null default '2026-12-01 00:00:00-03'
);
insert into public.config (id) values (1) on conflict do nothing;

create table if not exists public.produtos (
  id            serial primary key,
  cat           text not null check (cat in ('combos','vips','kits','unban')),
  nome          text not null,
  descricao     text not null default '',
  preco         numeric(10,2) not null check (preco > 0),
  preco_antigo  numeric(10,2) check (preco_antigo is null or preco_antigo > 0),
  promo         boolean not null default false,  -- desconto só vale até o fim da promoção
  tag           text,
  duracao       text not null default '',
  inclui        text[] not null default '{}',
  ordem         int not null default 0,
  ativo         boolean not null default true
);

create table if not exists public.cupons (
  codigo    text primary key check (codigo = upper(codigo) and codigo ~ '^[A-Z0-9]{3,20}$'),
  tipo      text not null check (tipo in ('%','R$')),
  valor     numeric(10,2) not null check (valor > 0),
  validade  date not null,
  minimo    numeric(10,2) not null default 0,
  cats      text[],              -- null = vale para tudo
  limite    int,                 -- null = sem limite de usos
  ativo     boolean not null default true
);

create table if not exists public.pedidos (
  id           bigserial primary key,
  codigo       text not null unique,
  criado_em    timestamptz not null default now(),
  nome         text not null,
  nick         text not null,
  discord      text not null,
  itens        jsonb not null,
  subtotal     numeric(10,2) not null,
  desconto     numeric(10,2) not null default 0,
  total        numeric(10,2) not null,
  cupom        text,
  status       text not null default 'pendente' check (status in ('pendente','pago','entregue','cancelado')),
  pago_em      timestamptz,
  entregue_em  timestamptz,
  obs          text not null default ''
);
create index if not exists pedidos_criado_idx on public.pedidos (criado_em desc);
create index if not exists pedidos_nick_idx on public.pedidos (lower(nick));

-- Ninguém acessa as tabelas direto: tudo passa pelas funções abaixo.
alter table public.admins   enable row level security;
alter table public.config   enable row level security;
alter table public.produtos enable row level security;
alter table public.cupons   enable row level security;
alter table public.pedidos  enable row level security;

-- ---------- AJUDANTES ----------
create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from admins where user_id = auth.uid());
$$;

create or replace function public.promo_ativa() returns boolean
language sql stable security definer set search_path = public as $$
  select now() < (select promo_fim from config where id = 1);
$$;

create or replace function public.preco_atual(p public.produtos) returns numeric
language sql stable security definer set search_path = public as $$
  select case when p.promo and not promo_ativa() then coalesce(p.preco_antigo, p.preco) else p.preco end;
$$;

create or replace function public.inicio_mes() returns timestamptz
language sql stable as $$
  select (date_trunc('month', now() at time zone 'America/Sao_Paulo')) at time zone 'America/Sao_Paulo';
$$;

-- Calcula subtotal, desconto e linhas a partir dos preços DO BANCO (o navegador não manda preço).
create or replace function public.calcular(p_itens jsonb, p_cupom text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  it jsonb; pr produtos; q int; v numeric; linhas jsonb := '[]'; sub numeric := 0;
  c cupons; base numeric := 0; desc_ numeric := 0; usos int; erro text := null; cod text;
begin
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then
    raise exception 'Carrinho vazio';
  end if;
  if jsonb_array_length(p_itens) > 20 then raise exception 'Itens demais no carrinho'; end if;
  for it in select * from jsonb_array_elements(p_itens) loop
    select * into pr from produtos where id = (it->>'id')::int and ativo;
    if not found then raise exception 'Produto indisponível: %', it->>'id'; end if;
    q := coalesce((it->>'qtd')::int, 0);
    if q < 1 or q > 20 then raise exception 'Quantidade inválida'; end if;
    v := preco_atual(pr);
    sub := sub + v * q;
    linhas := linhas || jsonb_build_object('id', pr.id, 'nome', pr.nome, 'cat', pr.cat, 'qtd', q, 'preco', v);
  end loop;

  cod := nullif(upper(trim(coalesce(p_cupom, ''))), '');
  if cod is not null then
    select * into c from cupons where codigo = cod and ativo;
    if not found then erro := 'Cupom não encontrado';
    elsif current_date > c.validade then erro := 'Este cupom expirou';
    elsif sub < c.minimo then erro := 'Pedido mínimo de R$ ' || replace(to_char(c.minimo, 'FM999990.00'), '.', ',') || ' para este cupom';
    else
      if c.limite is not null then
        select count(*) into usos from pedidos where cupom = cod and status <> 'cancelado';
        if usos >= c.limite then erro := 'Este cupom esgotou'; end if;
      end if;
      if erro is null then
        select coalesce(sum((l->>'preco')::numeric * (l->>'qtd')::int), 0) into base
          from jsonb_array_elements(linhas) l
          where c.cats is null or (l->>'cat') = any (c.cats);
        if base = 0 then erro := 'Cupom válido só para: ' || array_to_string(c.cats, ', ');
        else desc_ := round(least(base, case when c.tipo = '%' then base * c.valor / 100 else c.valor end), 2);
        end if;
      end if;
    end if;
  end if;

  return jsonb_build_object('linhas', linhas, 'subtotal', round(sub, 2), 'desconto', desc_,
    'total', round(sub - desc_, 2), 'cupom', case when erro is null then cod end, 'erro_cupom', erro);
end $$;

-- ---------- FUNÇÕES PÚBLICAS (loja) ----------
create or replace function public.loja_dados() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'config', (select jsonb_build_object('ip', ip, 'online', online, 'discord_url', discord_url,
                 'pix_chave', pix_chave, 'pix_nome', pix_nome, 'pix_cidade', pix_cidade,
                 'promo_nome', promo_nome, 'promo_texto', promo_texto, 'promo_fim', promo_fim)
               from config where id = 1),
    'produtos', coalesce((select jsonb_agg(jsonb_build_object(
                 'id', p.id, 'cat', p.cat, 'n', p.nome, 'd', p.descricao, 'v', preco_atual(p),
                 'old', case when p.preco_antigo is not null and (not p.promo or promo_ativa()) then p.preco_antigo end,
                 'promo', p.promo and promo_ativa(), 'tag', p.tag, 'dur', p.duracao, 'inc', to_jsonb(p.inclui))
                 order by p.ordem, p.id) from produtos p where p.ativo), '[]'),
    'meta', (select jsonb_build_object('valor', c.meta_valor, 'marcos', c.marcos,
               'arrecadado', c.meta_extra + coalesce((select sum(total) from pedidos
                  where status in ('pago','entregue') and pago_em >= inicio_mes()), 0))
             from config c where c.id = 1),
    'ranking', coalesce((select jsonb_agg(r) from (
                 select min(nick) as n, sum(total) as v from pedidos
                 where status in ('pago','entregue') and pago_em >= inicio_mes()
                 group by lower(nick) order by sum(total) desc, min(pago_em) limit 3) r), '[]')
  );
$$;

create or replace function public.checar_cupom(p_cupom text, p_itens jsonb) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  r := calcular(p_itens, p_cupom);
  return jsonb_build_object('ok', r->>'erro_cupom' is null, 'erro', r->>'erro_cupom',
    'desconto', r->'desconto', 'subtotal', r->'subtotal', 'total', r->'total');
end $$;

create or replace function public.criar_pedido(p_nome text, p_nick text, p_discord text, p_itens jsonb, p_cupom text default null)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare r jsonb; cod text; recentes int; chars text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; i int;
begin
  p_nome := regexp_replace(trim(coalesce(p_nome,'')), '\s+', ' ', 'g');
  p_nick := trim(coalesce(p_nick,''));
  p_discord := lower(regexp_replace(trim(coalesce(p_discord,'')), '^@', ''));
  if p_nome !~ '^[A-Za-zÀ-ÿ''’.-]{2,}( [A-Za-zÀ-ÿ''’.-]+)+$' or length(p_nome) > 80 then raise exception 'Nome inválido'; end if;
  if p_nick !~ '^[A-Za-z0-9_]{3,16}$' then raise exception 'Nick inválido'; end if;
  if p_discord !~ '^[a-z0-9_.]{2,32}$' or p_discord like '%..%' then raise exception 'Discord inválido'; end if;

  -- anti-spam: no máximo 5 pedidos pendentes por nick na última hora
  select count(*) into recentes from pedidos
   where lower(nick) = lower(p_nick) and status = 'pendente' and criado_em > now() - interval '1 hour';
  if recentes >= 5 then raise exception 'Muitos pedidos pendentes. Aguarde a equipe conferir.'; end if;

  r := calcular(p_itens, p_cupom);
  if r->>'erro_cupom' is not null then raise exception '%', r->>'erro_cupom'; end if;

  loop
    cod := 'AERO';
    for i in 1..6 loop cod := cod || substr(chars, 1 + floor(random() * 32)::int, 1); end loop;
    exit when not exists (select 1 from pedidos where codigo = cod);
  end loop;

  insert into pedidos (codigo, nome, nick, discord, itens, subtotal, desconto, total, cupom)
  values (cod, p_nome, p_nick, p_discord, r->'linhas', (r->>'subtotal')::numeric,
          (r->>'desconto')::numeric, (r->>'total')::numeric, r->>'cupom');

  return jsonb_build_object('codigo', cod, 'total', r->'total', 'subtotal', r->'subtotal',
                            'desconto', r->'desconto', 'itens', r->'linhas', 'cupom', r->>'cupom');
end $$;

-- ---------- FUNÇÕES DO ADMIN ----------
create or replace function public.admin_check() returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Acesso negado'; end if;
end $$;

create or replace function public.admin_dados() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform admin_check();
  return jsonb_build_object(
    'pedidos', coalesce((select jsonb_agg(to_jsonb(p) order by p.criado_em desc)
                 from (select * from pedidos order by criado_em desc limit 500) p), '[]'),
    'produtos', coalesce((select jsonb_agg(to_jsonb(p) order by p.ordem, p.id) from produtos p), '[]'),
    'cupons', coalesce((select jsonb_agg(to_jsonb(c) || jsonb_build_object('usos',
                 (select count(*) from pedidos where cupom = c.codigo and status <> 'cancelado')) order by c.codigo)
                 from cupons c), '[]'),
    'config', (select to_jsonb(c) from config c where id = 1),
    'loja', loja_dados()
  );
end $$;

create or replace function public.admin_status_pedido(p_id bigint, p_status text) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  perform admin_check();
  if p_status not in ('pendente','pago','entregue','cancelado') then raise exception 'Status inválido'; end if;
  update pedidos set status = p_status,
    pago_em = case when p_status in ('pago','entregue') then coalesce(pago_em, now()) when p_status = 'pendente' then null else pago_em end,
    entregue_em = case when p_status = 'entregue' then coalesce(entregue_em, now()) when p_status in ('pendente','pago') then null else entregue_em end
  where id = p_id;
  if not found then raise exception 'Pedido não encontrado'; end if;
end $$;

create or replace function public.admin_obs_pedido(p_id bigint, p_obs text) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  perform admin_check();
  update pedidos set obs = left(coalesce(p_obs, ''), 500) where id = p_id;
end $$;

create or replace function public.admin_salvar_produto(p jsonb) returns int
language plpgsql volatile security definer set search_path = public as $$
declare novo int;
begin
  perform admin_check();
  if (p->>'id') is null then
    insert into produtos (cat, nome, descricao, preco, preco_antigo, promo, tag, duracao, inclui, ordem, ativo)
    values (p->>'cat', p->>'nome', coalesce(p->>'descricao',''), (p->>'preco')::numeric, nullif(p->>'preco_antigo','')::numeric,
            coalesce((p->>'promo')::boolean, false), nullif(p->>'tag',''), coalesce(p->>'duracao',''),
            coalesce(array(select jsonb_array_elements_text(p->'inclui')), '{}'), coalesce((p->>'ordem')::int, 0),
            coalesce((p->>'ativo')::boolean, true))
    returning id into novo;
    return novo;
  end if;
  update produtos set cat = p->>'cat', nome = p->>'nome', descricao = coalesce(p->>'descricao',''),
    preco = (p->>'preco')::numeric, preco_antigo = nullif(p->>'preco_antigo','')::numeric,
    promo = coalesce((p->>'promo')::boolean, false), tag = nullif(p->>'tag',''), duracao = coalesce(p->>'duracao',''),
    inclui = coalesce(array(select jsonb_array_elements_text(p->'inclui')), '{}'),
    ordem = coalesce((p->>'ordem')::int, 0), ativo = coalesce((p->>'ativo')::boolean, true)
  where id = (p->>'id')::int;
  return (p->>'id')::int;
end $$;

create or replace function public.admin_excluir_produto(p_id int) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  perform admin_check();
  delete from produtos where id = p_id;
end $$;

create or replace function public.admin_salvar_cupom(c jsonb) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  perform admin_check();
  insert into cupons (codigo, tipo, valor, validade, minimo, cats, limite, ativo)
  values (upper(c->>'codigo'), c->>'tipo', (c->>'valor')::numeric, (c->>'validade')::date,
          coalesce(nullif(c->>'minimo','')::numeric, 0),
          case when jsonb_typeof(c->'cats') = 'array' and jsonb_array_length(c->'cats') > 0
               then array(select jsonb_array_elements_text(c->'cats')) end,
          nullif(c->>'limite','')::int, coalesce((c->>'ativo')::boolean, true))
  on conflict (codigo) do update set tipo = excluded.tipo, valor = excluded.valor, validade = excluded.validade,
    minimo = excluded.minimo, cats = excluded.cats, limite = excluded.limite, ativo = excluded.ativo;
end $$;

create or replace function public.admin_excluir_cupom(p_codigo text) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  perform admin_check();
  delete from cupons where codigo = upper(p_codigo);
end $$;

create or replace function public.admin_salvar_config(c jsonb) returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  perform admin_check();
  update config set
    ip = coalesce(c->>'ip', ip), online = coalesce((c->>'online')::int, online),
    discord_url = coalesce(c->>'discord_url', discord_url),
    pix_chave = coalesce(c->>'pix_chave', pix_chave), pix_nome = coalesce(c->>'pix_nome', pix_nome),
    pix_cidade = coalesce(c->>'pix_cidade', pix_cidade),
    meta_valor = coalesce((c->>'meta_valor')::numeric, meta_valor), meta_extra = coalesce((c->>'meta_extra')::numeric, meta_extra),
    marcos = coalesce(c->'marcos', marcos),
    promo_nome = coalesce(c->>'promo_nome', promo_nome), promo_texto = coalesce(c->>'promo_texto', promo_texto),
    promo_fim = coalesce((c->>'promo_fim')::timestamptz, promo_fim)
  where id = 1;
end $$;

-- ---------- PERMISSÕES ----------
revoke all on all functions in schema public from public, anon, authenticated;
grant execute on function public.loja_dados(), public.checar_cupom(text, jsonb),
  public.criar_pedido(text, text, text, jsonb, text) to anon, authenticated;
grant execute on function public.is_admin(), public.admin_dados(), public.admin_status_pedido(bigint, text),
  public.admin_obs_pedido(bigint, text), public.admin_salvar_produto(jsonb), public.admin_excluir_produto(int),
  public.admin_salvar_cupom(jsonb), public.admin_excluir_cupom(text), public.admin_salvar_config(jsonb) to authenticated;

-- ---------- PRODUTOS E CUPONS INICIAIS (só entram se as tabelas estiverem vazias) ----------
insert into public.produtos (cat, nome, descricao, preco, preco_antigo, promo, tag, duracao, inclui, ordem)
select * from (values
  ('combos','Combo Iniciante','Comece forte: VIP e os dois kits num pacote só.',26.90,37.70,true,'Black Aero','VIP por 30 dias',array['VIP Nuvem (30 dias)','Kit Guerreiro','Kit Construtor'],1),
  ('combos','Combo Dominador','Para quem quer dominar o PvP e construir rápido.',41.90,57.70,true,'Mais completo','VIP por 30 dias',array['VIP Aurora (30 dias)','Kit Guerreiro','Kit Construtor'],2),
  ('combos','Combo Cosmos Supremo','O pacote completo com o VIP mais alto do servidor.',54.90,72.70,true,null,'VIP por 30 dias',array['VIP Cosmos (30 dias)','Kit Guerreiro','Kit Construtor'],3),
  ('vips','VIP Nuvem','O primeiro passo para se destacar no Aero MC.',14.90,null,false,null,'30 dias',array['Tag [NUVEM] azul no chat','Kit Nuvem toda semana','/fly no lobby','1 home extra (/sethome)'],10),
  ('vips','VIP Aurora','O VIP mais escolhido: comandos que economizam tempo todo dia.',24.90,34.90,true,'Mais vendido','30 dias',array['Tudo do VIP Nuvem','Tag [AURORA] roxa no chat','/craft e /ec (baú do fim) em qualquer lugar','3 homes extras','Kit Aurora toda semana'],11),
  ('vips','VIP Cosmos','O topo do servidor: todos os benefícios e visual exclusivo.',49.90,null,false,null,'30 dias',array['Tudo do VIP Aurora','Tag [COSMOS] rosa no chat','Partículas exclusivas','/nick com cores','Kit Cosmos todo dia','5 homes extras'],12),
  ('kits','Kit Guerreiro','Pronto para o PvP assim que entrar no mapa.',12.90,null,false,null,'Uso único',array['Espada de diamante Afiação IV','Armadura de diamante Proteção III','16 maçãs douradas','64 flechas + arco Força III'],20),
  ('kits','Kit Construtor','Tudo para levantar sua base rápido.',7.90,9.90,true,null,'Uso único',array['64 stacks de blocos variados','Picareta e machado Eficiência V','32 tochas e 16 baús'],21),
  ('unban','Unban','Uma segunda chance para voltar ao servidor.',24.90,null,false,null,'Uso único',array['Remove 1 banimento','Não vale para ban por hack ou chargeback','Limite de 1 por conta'],30)
) v where not exists (select 1 from public.produtos);

insert into public.cupons (codigo, tipo, valor, validade, minimo, cats, limite)
select * from (values
  ('AERO10','%',10.00,date '2026-12-31',0.00,null::text[],100),
  ('BLACK15','%',15.00,date '2026-11-30',30.00,null::text[],50),
  ('VIP5','R$',5.00,date '2026-12-31',20.00,array['vips'],null::int)
) v where not exists (select 1 from public.cupons);

-- =====================================================================
--  ÚLTIMO PASSO (rode separado, depois de criar seu usuário em
--  Authentication > Users > Add user). Troque pelo SEU e-mail:
--
--  insert into public.admins (user_id)
--  select id from auth.users where email = 'seu-email@exemplo.com';
-- =====================================================================
