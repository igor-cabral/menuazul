// Worker /api/ia: streaming, ações validadas, troca de modelo, tempo limite e devolução da pergunta. Roda só com Node (sem rede, Gemini e Supabase simulados).
import w from '../worker/index.js';
let n = 0, f = 0; const ok = (c, m) => { c ? n++ : (f++, console.log('  ✗', m)); if (c) console.log('  ✓', m); };
const T = '11111111-1111-1111-1111-111111111111';
const CARD = [{ id: 'lin', nome: 'Linguiça', preco: 40, esgotado: false }, { id: 'chope', nome: 'Chope', preco: 12, esgotado: false }, { id: 'pz', nome: 'Pizza', opcoes: [{ opcao: 'G', preco: 60 }], esgotado: false }];
const env = { GEMINI_API_KEY: 'g', SUPABASE_URL: 'https://p.supabase.co', SUPABASE_KEY: 'k', GEMINI_MODEL: 'gemini-3.8-flash,gemini-2.5-flash', GEMINI_TIMEOUT_MS: 150 };
let calls, modelo, sinal;   // modelo: função (nomeModelo, corpo) => Response
const enc = new TextEncoder();
const sse = (...evs) => new Response(new ReadableStream({ async start(c) { for (const e of evs) { if (e === 'HANG') { await new Promise((_, rej) => sinal.addEventListener('abort', () => rej(new Error('abort')))).catch(() => c.error(new Error('abort'))); return; } if (e === 'BREAK') { c.error(new Error('x')); return; } c.enqueue(enc.encode(e)); await new Promise(r => setTimeout(r, 5)); } c.close(); } }), { status: 200 });
const ev = o => 'data: ' + JSON.stringify(o) + '\n\n';
const part = (...parts) => ev({ candidates: [{ content: { parts } }] });
globalThis.fetch = async (url, init) => {
  url = String(url); const corpo = JSON.parse(init.body || '{}'); calls.push([url, corpo]);
  if (url.includes('/rpc/admin_ia_contexto')) return new Response(JSON.stringify({ restaurante: 'Choperia', limite: 15, restante: 14, dados: { cardapio: CARD } }));
  if (url.includes('/rpc/admin_ia_devolver')) return new Response(JSON.stringify({ limite: 15, restante: 15 }));
  const m = url.split('/models/')[1].split(':')[0]; sinal = init.signal; return modelo(m, corpo, init);
};
async function pedir(body, hd) {
  const r = await w.fetch(new Request('https://x.dev/api/ia', { method: 'POST', headers: hd || {}, body: JSON.stringify(body) }), env, { waitUntil() {} });
  if (!(r.headers.get('content-type') || '').includes('event-stream')) return { status: r.status, json: await r.json(), eventos: [] };
  const txt = await r.text(); return { status: r.status, eventos: txt.split('\n\n').filter(Boolean).map(l => JSON.parse(l.replace(/^data: /, ''))) };
}
const reset = (fn) => { calls = []; modelo = fn; };
const q = { token: T, pergunta: 'melhor horário para promoção?', dias: 30 };

console.log('1) streaming: texto em pedaços (inclusive um evento cortado ao meio) e ação válida');
reset(() => { const a = part({ text: 'Sábado ' }), b = part({ text: 'é o pico.' }), c = part({ functionCall: { name: 'criar_combo', args: { nome: 'Combo Boteco', itens: ['lin', 'chope'], preco: 45 } } });
  return sse(a.slice(0, 20), a.slice(20), b, c); });
let r = await pedir(q);
ok(r.eventos[0].ini && r.eventos[0].restante === 14, 'primeiro evento informa as perguntas restantes');
ok(r.eventos.filter(e => e.t).map(e => e.t).join('') === 'Sábado é o pico.', 'texto chega em pedaços e remontado fica íntegro');
const ac = r.eventos.find(e => e.acao); ok(ac && ac.acao.tipo === 'combo' && ac.acao.params.preco === 45 && /economiza R\$ 7,00/.test(ac.acao.linhas.join(' ')), 'ação de combo validada com a economia calculada');
ok(r.eventos[r.eventos.length - 1].fim === true, 'termina com {fim}');
ok(calls.find(c => c[0].includes('streamGenerateContent') && c[0].includes('alt=sse')) && calls.find(c => c[1].tools), 'usa streamGenerateContent com as ferramentas');
ok(calls.find(c => c[1].systemInstruction)[1].generationConfig.thinkingConfig, 'raciocínio limitado');

console.log('2) ações inventadas ou inválidas são descartadas');
reset(() => sse(part({ text: 'ok' }), part({ functionCall: { name: 'criar_combo', args: { nome: 'Fantasma', itens: ['lin', 'nao-existe'], preco: 10 } } }),
  part({ functionCall: { name: 'criar_combo', args: { nome: 'Caro', itens: ['lin', 'chope'], preco: 60 } } }),
  part({ functionCall: { name: 'criar_combo', args: { nome: 'Com pizza', itens: ['lin', 'pz'], preco: 10 } } }),
  part({ functionCall: { name: 'criar_promocao', args: { itens: ['chope'], desconto_pct: 90, duracao_horas: 2 } } }),
  part({ functionCall: { name: 'apagar_tudo', args: {} } })));
r = await pedir(q); ok(!r.eventos.some(e => e.acao) && r.eventos.at(-1).fim, 'nenhuma ação inválida chega ao dono');

console.log('3) promoção com horário (happy hour)');
reset(() => sse(part({ text: 'x' }), part({ functionCall: { name: 'criar_promocao', args: { itens: ['chope', 'pz'], desconto_pct: 20, duracao_horas: 168, dias: [5, 6, 5], das: '18:00', ate_as: '20:00' } } })));
r = await pedir(q); const pa = r.eventos.find(e => e.acao);
ok(pa && pa.acao.params.pct === 20 && pa.acao.params.horas === 168 && JSON.stringify(pa.acao.params.janela) === '{"dias":[5,6],"de":"18:00","ate":"20:00"}', 'promoção com janela diária');
ok(/7 dia\(s\)/.test(pa.acao.titulo) && /sex\/sáb das 18:00 às 20:00/.test(pa.acao.linhas[0]), 'cartão em português com dias e horário');

console.log('4) modelo travado (sem resposta) -> próximo modelo, sem descontar');
reset(m => m === 'gemini-3.8-flash' ? sse('HANG') : sse(part({ text: 'veio do m2' })));
r = await pedir(q); ok(r.eventos.some(e => e.t === 'veio do m2') && r.eventos.at(-1).fim, 'cai no segundo modelo depois do tempo limite');
ok(!calls.some(c => c[0].includes('devolver')), 'não devolveu pergunta (deu certo)');

console.log('5) erro 524/429 no primeiro, ok no segundo; todos falham -> erro e a pergunta volta');
reset(m => m === 'gemini-3.8-flash' ? new Response('{}', { status: 524 }) : sse(part({ text: 'ok2' })));
r = await pedir(q); ok(r.eventos.some(e => e.t === 'ok2'), 'HTTP 524 troca de modelo');
reset(() => new Response(JSON.stringify({ error: { message: 'quota' } }), { status: 429 }));
r = await pedir(q); const er = r.eventos.at(-1); ok(er.erro && /limite/.test(er.erro) && /gemini-3\.8-flash: HTTP 429.*gemini-2\.5-flash: HTTP 429/.test(er.detalhe) && er.restante === 15, 'tudo sem cota: erro claro, detalhe de cada modelo e pergunta devolvida');
ok(calls.some(c => c[0].includes('devolver')), 'chamou admin_ia_devolver');

console.log('6) chave inválida para na hora; modelo sem ferramentas repete só com texto');
reset(() => new Response(JSON.stringify({ error: { message: 'API key not valid' } }), { status: 400 }));
r = await pedir(q); ok(r.eventos.at(-1).erro && calls.filter(c => c[0].includes('streamGenerate')).length === 1, 'HTTP 400 (chave inválida): para na hora, sem tentar outros modelos');
reset((m, corpo) => corpo.tools ? new Response(JSON.stringify({ error: { message: 'Function calling is not supported' } }), { status: 400 }) : sse(part({ text: 'só texto' })));
r = await pedir(q); ok(r.eventos.some(e => e.t === 'só texto') && r.eventos.at(-1).fim, 'sem suporte a ferramentas: segue só com texto');

console.log('7) interrompida no meio: mostra o que veio e NÃO devolve');
reset(() => sse(part({ text: 'começo da resposta' }), 'BREAK'));
r = await pedir(q); ok(r.eventos.some(e => e.t === 'começo da resposta') && r.eventos.at(-1).parcial === true, 'marca como parcial');
ok(!calls.some(c => c[0].includes('devolver')) && calls.filter(c => c[0].includes('streamGenerate')).length === 1, 'não devolve a pergunta nem troca de modelo no meio da resposta');

console.log('8) validações antes de gastar a pergunta');
reset(() => sse(part({ text: 'x' })));
ok((await pedir({ token: 'x', pergunta: 'oi tudo' })).status === 401, 'token inválido');
ok((await pedir({ token: T, pergunta: '' })).status === 400, 'pergunta vazia');
ok((await pedir(q, { origin: 'https://evil.com' })).status === 403, 'origem diferente');
ok((await w.fetch(new Request('https://x.dev/api/ia'), env)).status === 405, 'GET recusado');
ok((await w.fetch(new Request('https://x.dev/api/ia', { method: 'POST', body: '{}' }), {})).status === 503, 'sem chaves configuradas');
ok((await w.fetch(new Request('https://x.dev/foo.js'), env)).status === 404, 'outros caminhos: 404');
console.log(f ? '\n' + f + ' falha(s)' : '\nOK: ' + n + ' verificações'); process.exit(f ? 1 : 0);
