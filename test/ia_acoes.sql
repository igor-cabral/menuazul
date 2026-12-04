\set ON_ERROR_STOP 0
insert into auth.users (id,email,senha) values ('11111111-1111-1111-1111-111111111111','d@x.com','x') on conflict do nothing;
insert into plataforma_admins values ('11111111-1111-1111-1111-111111111111') on conflict do nothing;
set role authenticated; select set_config('request.jwt.claim.sub','11111111-1111-1111-1111-111111111111',false);
select (plataforma_criar_restaurante('acoes','Choperia','dono','Dono','secreta1')->>'id') as rid \gset
select plataforma_publicar(:'rid'::uuid,
 '{"name":"Choperia","options":{},"categories":[{"id":"c1","name":"Petiscos","items":[{"id":"lin","name":"Linguiça","price":"40,00","variants":[],"addons":[]},{"id":"bat","name":"Batata","price":"25,00","variants":[],"addons":[]}]},{"id":"c2","name":"Bebidas","items":[{"id":"chope","name":"Chope","price":"12,00","variants":[],"addons":[]},{"id":"pz","name":"Pizza","price":"","variants":[{"label":"G","price":"60,00"}],"addons":[]}]}]}'::jsonb,
 '[{"id":"lin","nome":"Linguiça","preco":40,"variantes":[],"adicionais":[],"esgotado":false},{"id":"bat","nome":"Batata","preco":25,"variantes":[],"adicionais":[],"esgotado":false},{"id":"chope","nome":"Chope","preco":12,"variantes":[],"adicionais":[],"esgotado":false},{"id":"pz","nome":"Pizza","preco":0,"variantes":[{"l":"G","p":60}],"adicionais":[],"esgotado":false}]'::jsonb) is not null as publicou;
reset role; set role anon;
select (staff_login('acoes','dono','secreta1')->>'token') as tok \gset
\echo '--- 1 combo valido (Linguiça 40 + Chope 12 = 52, por 45)'
select admin_ia_acao(:'tok'::uuid,'combo','{"nome":"Combo Boteco","itens":["lin","chope"],"preco":45}'::jsonb)->>'resumo';
reset role;
select c->>'name' as categoria, i->>'name' as item, i->>'price' as preco, i->'combo' as combo from restaurantes r, jsonb_array_elements(r.cardapio->'categories') c, jsonb_array_elements(c->'items') i where r.slug='acoes' and c->>'name'='Combos';
select id, nome, preco from cardapio where restaurante_id=:'rid'::uuid and id like 'cb-%';
set role anon;
\echo '--- 2 combos invalidos (esperado erros): preco >= soma, item com opcoes, 1 item, nome repetido'
select admin_ia_acao(:'tok'::uuid,'combo','{"nome":"Caro","itens":["lin","chope"],"preco":52}'::jsonb);
select admin_ia_acao(:'tok'::uuid,'combo','{"nome":"Com pizza","itens":["lin","pz"],"preco":10}'::jsonb);
select admin_ia_acao(:'tok'::uuid,'combo','{"nome":"Solo","itens":["lin"],"preco":10}'::jsonb);
select admin_ia_acao(:'tok'::uuid,'combo','{"nome":"combo boteco","itens":["lin","bat"],"preco":50}'::jsonb);
select admin_ia_acao(:'tok'::uuid,'combo','{"nome":"Fantasma","itens":["lin","nao-existe"],"preco":10}'::jsonb);
\echo '--- 3 promocao 20% Chope por 3h; Pizza G 60 -> 48 (tambem aceita item com opcoes)'
select admin_ia_acao(:'tok'::uuid,'promocao','{"itens":["chope","pz"],"pct":20,"horas":3}'::jsonb)->>'resumo';
reset role;
select id, promo from cardapio where restaurante_id=:'rid'::uuid and promo is not null order by id;
select i->>'id', i->'promo' from restaurantes r, jsonb_array_elements(r.cardapio->'categories') c, jsonb_array_elements(c->'items') i where r.slug='acoes' and i->'promo' is not null and jsonb_typeof(i->'promo')='object' order by 1;
\echo '--- 4 preco real no pedido: abre mesa, pede Chope (12 -> 9,60) e Pizza G (60 -> 48,00)'
set role anon;
select admin_ia_acao(:'tok'::uuid,'promocao','{"itens":["lin"],"pct":60,"horas":3}'::jsonb);
select admin_ia_acao(:'tok'::uuid,'promocao','{"itens":["lin"],"pct":10,"horas":999}'::jsonb);
select admin_ia_acao(:'tok'::uuid,'promocao','{"itens":["lin"],"pct":10,"horas":2,"janela":{"dias":[1,2],"de":"25:00","ate":"20:00"}}'::jsonb);
\echo '--- 5 desfazer a promoção e o combo'
select jsonb_array_length(admin_ia_acoes(:'tok'::uuid)) acoes;
\echo '--- 6 preço no pedido com promoção (superusuário cria a comanda): Chope 12->9,60 | Pizza G 60->48,00 | Linguiça 40 (sem promoção) | Combo 45'
reset role;
insert into mesas (restaurante_id, numero, codigo) values (:'rid'::uuid, '77', 'zz77') on conflict do nothing;
insert into comandas (mesa_id) select id from mesas where restaurante_id=:'rid'::uuid and numero='77' on conflict do nothing;
select _criar_pedido(c.id, null, (select jsonb_build_array(
   jsonb_build_object('id','chope','q',1), jsonb_build_object('id','pz','v','G','q',1), jsonb_build_object('id','lin','q',1),
   jsonb_build_object('id',(select id from cardapio where restaurante_id=:'rid'::uuid and id like 'cb-%'),'q',1))), null, true) is not null as pediu
  from comandas c join mesas m on m.id=c.mesa_id where m.restaurante_id=:'rid'::uuid and m.numero='77' and c.status='aberta';
select i.nome, i.preco_unit from pedido_itens i join pedidos p on p.id=i.pedido_id join comandas c on c.id=p.comanda_id join mesas m on m.id=c.mesa_id where m.restaurante_id=:'rid'::uuid order by i.ordem;
\echo '--- 7 promoção com janela fora do horário NÃO desconta (janela de 1 min num horário que já passou)'
update cardapio set promo = jsonb_build_object('pct',50,'ate','2099-01-01T00:00:00Z','janela',jsonb_build_object('dias','[]'::jsonb,'de','03:00','ate','03:01')) where restaurante_id=:'rid'::uuid and id='lin';
select _criar_pedido(c.id, null, '[{"id":"lin","q":1}]'::jsonb, null, true) is not null from comandas c join mesas m on m.id=c.mesa_id where m.restaurante_id=:'rid'::uuid and m.numero='77' and c.status='aberta';
select i.preco_unit as lin_fora_da_janela from pedido_itens i join pedidos p on p.id=i.pedido_id where i.item_id='lin' order by p.criado_em desc, i.ordem desc limit 1;
update cardapio set promo = jsonb_build_object('pct',50,'ate','2000-01-01T00:00:00Z') where restaurante_id=:'rid'::uuid and id='lin';
select _criar_pedido(c.id, null, '[{"id":"lin","q":1}]'::jsonb, null, true) is not null from comandas c join mesas m on m.id=c.mesa_id where m.restaurante_id=:'rid'::uuid and m.numero='77' and c.status='aberta';
select i.preco_unit as lin_promo_vencida from pedido_itens i join pedidos p on p.id=i.pedido_id where i.item_id='lin' order by p.criado_em desc, i.ordem desc limit 1;
update cardapio set promo = null where restaurante_id=:'rid'::uuid and id='lin';
\echo '--- 8 desfazer: promoção volta ao que era; combo some do modelo e da tabela'
set role anon;
select a->>'id' as acao_promo from jsonb_array_elements(admin_ia_acoes(:'tok'::uuid)) a where a->>'tipo'='promocao' \gset
select a->>'id' as acao_combo from jsonb_array_elements(admin_ia_acoes(:'tok'::uuid)) a where a->>'tipo'='combo' \gset
select admin_ia_desfazer(:'tok'::uuid, :'acao_promo'::uuid);
select admin_ia_desfazer(:'tok'::uuid, :'acao_combo'::uuid);
select admin_ia_desfazer(:'tok'::uuid, :'acao_combo'::uuid);
reset role;
select count(*) filter (where promo is not null) as promos_na_tabela, count(*) filter (where id like 'cb-%') as combos_na_tabela from cardapio where restaurante_id=:'rid'::uuid;
select (select count(*) from restaurantes r, jsonb_array_elements(r.cardapio->'categories') c, jsonb_array_elements(c->'items') i where r.slug='acoes' and i->>'id' like 'cb-%') as combos_no_modelo,
       (select count(*) from restaurantes r, jsonb_array_elements(r.cardapio->'categories') c, jsonb_array_elements(c->'items') i where r.slug='acoes' and jsonb_typeof(i->'promo')='object') as promos_no_modelo;
