/* Nervia Studio: prontuário (tabelas std_prontuario e std_pront_acesso). Carregado antes do script do index, usa as funções dele.
   Só quem a pessoa responsável autorizou lê; a equipe Nervia não. Registro não muda nem se apaga: correção = complemento.
   Nada do que é digitado fica guardado no navegador. */
let PR = { pode: false, ligado: false }, PAC = null, REGS = [], FORM = null;   // PAC = aluno aberto; FORM = { tipo, de, chave, base }
const PR_TIPO = { avaliacao: "Avaliação", evolucao: "Evolução", complemento: "Complemento" };
const PR_CAMPOS = [                       // [chave, rótulo, linhas do campo (0 = uma linha)]
  ["", "Identificação"], ["nome_completo", "Nome completo", 0], ["nascimento", "Nascimento", 0], ["genero", "Gênero", 0], ["estado_civil", "Estado civil", 0], ["naturalidade", "Naturalidade", 0], ["profissao", "Profissão", 0], ["endereco", "Endereço", 0],
  ["", "Avaliação"], ["queixa", "Queixa principal", 2], ["historico", "História, antecedentes e tratamentos anteriores", 4], ["exame", "Exame físico", 4], ["exames_complementares", "Exames complementares", 2],
  ["diagnostico", "Diagnóstico e prognóstico fisioterapêutico", 3], ["objetivos", "Objetivos", 2], ["plano", "Plano de tratamento (técnicas, recursos, número de atendimentos)", 4]];
const prData = t => `${diaDe(t).split("-").reverse().join("/")} às ${horaDe(t)}`;
const prNasc = v => /^\d{4}-\d\d-\d\d$/.test(v) ? v.split("-").reverse().join("/") : v;

const prLer = async imprimir => { REGS = await rpc("std_pront_ler", { p_aluno: PAC, p_imprimir: !!imprimir }); };
function prFechar() { PAC = null; REGS = []; FORM = null; $("folha").innerHTML = ""; }
// texto digitado e não salvo
const prValores = () => FORM && $("fPron") ? JSON.stringify([...$("fPron").querySelectorAll("input,textarea")].map(e => e.value)) : "";
const prSujo = () => !!FORM && prValores() !== FORM.base;
const prPodeSair = () => !prSujo() || confirm("O que você escreveu ainda não foi salvo. Sair sem salvar?");
window.addEventListener("beforeunload", e => { if (prSujo()) e.preventDefault(); });

async function prAbrir(alunoId, tipo, quandoFoi) {
  prFechar(); PAC = alunoId;
  try { await prLer(); } catch (e) { prFechar(); throw e; }
  ABA = "alunos"; aviso(""); desenhar(); scrollTo(0, 0);
  if (tipo) prForm(tipo, null, quandoFoi);
}
function prForm(tipo, de, quandoFoi) {
  const t = quandoFoi || new Date().toISOString(), al = aluno(PAC);
  FORM = { tipo, de, chave: crypto.randomUUID(), base: "" };
  const campo = ([k, r, l]) => !k ? `<h3 class="toda" style="margin-top:8px">${r}</h3>` : `<div class="campo ${l ? "toda" : ""}"><label for="p_${k}">${r}</label>${l ? `<textarea id="p_${k}" rows="${l}" maxlength="10000" ${k === "queixa" ? "required" : ""}></textarea>`
    : `<input id="p_${k}" maxlength="200" ${k === "nascimento" ? 'type="date"' : ""} value="${k === "nome_completo" ? esc(al.nome) : ""}">`}</div>`;
  const corpo = tipo === "avaliacao" ? `<div class="duas">${PR_CAMPOS.map(campo).join("")}</div>`
    : `<div class="campo"><label for="p_texto">${tipo === "evolucao" ? "O que foi feito e como o paciente respondeu" : "O que corrigir ou acrescentar"}</label><textarea id="p_texto" rows="8" maxlength="10000" required></textarea></div>`;
  $("prForm").innerHTML = `<form class="painel" id="fPron"><h3>${tipo === "complemento" ? "Complemento de " + PR_TIPO[REGS.find(r => r.id === de).tipo].toLowerCase() + " de " + prData(REGS.find(r => r.id === de).atendido_em) : "Nova " + PR_TIPO[tipo].toLowerCase()}</h3>
    ${tipo === "complemento" ? "" : `<div class="duas"><div class="campo"><label for="pDia">Dia do atendimento</label><input id="pDia" type="date" max="${hoje()}" value="${diaDe(t)}" required></div><div class="campo"><label for="pHora">Hora</label><input id="pHora" type="time" value="${horaDe(t)}" required></div></div>`}
    ${corpo}<p class="mut">Confira antes de salvar: depois o registro não pode ser alterado nem apagado, só complementado. Assina: ${esc(PR.nome)}, ${esc(PR.registro)}.</p><div id="prMsg" role="alert"></div><button class="btn">Salvar no prontuário</button> <button type="button" class="btn sec" data-pr="cancelar">Cancelar</button></form>`;
  FORM.base = prValores(); $("prForm").scrollIntoView({ block: "start" }); const f = $("fPron").querySelector("textarea"); if (f) f.focus({ preventScroll: true });
}
async function prSalvar() {
  const campos = {};
  $("fPron").querySelectorAll("[id^=p_]").forEach(e => { campos[e.id.slice(2)] = e.value; });
  try { await rpc("std_pront_registrar", { p: { aluno_id: PAC, tipo: FORM.tipo, complementa_id: FORM.de, dia: $("pDia") ? $("pDia").value : null, hora: $("pHora") ? $("pHora").value : null, campos, chave: FORM.chave } }); }
  catch (e) { $("prMsg").innerHTML = `<div class="msg erro">${esc(e.message)} O texto continua na tela.</div>`; return false; }   // junto do botão: o aviso do topo fica longe
  FORM = null;                            // já está salvo: falha na releitura não pode pedir para salvar de novo
  $("prForm").innerHTML = ""; scrollTo(0, 0);
  try { await prLer(); } catch { return "Registro salvo. Para vê-lo, volte aos alunos e abra o prontuário de novo."; }
  return "Registro salvo no prontuário.";
}

// um registro (com os complementos dele), igual na tela e na folha impressa
function prRegistro(r, tela) {
  const c = r.campos, comp = REGS.filter(x => x.complementa_id === r.id), txt = v => `<div class="ptxt">${esc(v)}</div>`;
  const quem = x => `<div class="mut">${esc(x.autor_nome)}, ${esc(x.autor_registro)} · registrado em ${prData(x.criado_em)}</div>`;
  const corpo = r.tipo === "avaliacao" ? PR_CAMPOS.filter(([k]) => k && c[k]).map(([k, rot]) => `<p class="pcampo"><b>${rot}</b></p>${txt(k === "nascimento" ? prNasc(c[k]) : c[k])}`).join("") : txt(c.texto);
  return `<article class="painel preg" data-reg="${r.id}"><div class="cab" style="margin-bottom:6px"><h3 style="margin:0">${PR_TIPO[r.tipo]} · ${prData(r.atendido_em)}</h3>${tela ? `<div class="dir"><button class="btn sec p" data-pr="complemento" data-de="${r.id}">+ Complemento</button></div>` : ""}</div>${quem(r)}${corpo}
    ${comp.map(x => `<div class="pcomp"><b>Complemento</b>${quem(x)}${txt(x.campos.texto)}</div>`).join("")}</article>`;
}
function prTela() {
  const al = aluno(PAC), l = REGS.filter(r => r.tipo !== "complemento").reverse(), falta = !PR.nome || !PR.registro;
  return `<div class="cab"><button class="btn sec p" data-pr="voltar">◀ Alunos</button><h2>Prontuário: ${esc(al.nome)}</h2><div class="dir">${l.length ? '<button class="btn sec p" data-pr="imprimir">Imprimir / PDF</button>' : ""}
    ${falta ? "" : `<button class="btn sec p" data-pr="avaliacao">+ Avaliação</button><button class="btn p" data-pr="evolucao">+ Evolução</button>`}</div></div>
    ${falta ? '<div class="msg av">Antes de escrever, preencha o seu nome e registro profissional em Configuração → Prontuário.</div>' : ""}<div id="prForm"></div>
    ${l.length ? l.map(r => prRegistro(r, true)).join("") : '<div class="painel"><p class="mut" style="margin:0">Nenhum registro ainda. Comece pela avaliação.</p></div>'}`;
}
async function prImprimir() {
  await prLer(true); const al = aluno(PAC);
  $("folha").innerHTML = `<h1>${esc(ST.nome)}</h1><h2>Prontuário de ${esc(al.nome)}</h2><p class="mut">Impresso em ${prData(new Date())} por ${esc(PR.nome || EU.email)}${ST.endereco ? " · " + esc(ST.endereco) : ""}</p>
    ${REGS.filter(r => r.tipo !== "complemento").map(r => prRegistro(r, false)).join("")}<p class="passina">Assinatura e carimbo: ______________________________________</p>`;
  window.print();                         // a folha continua montada (o iPhone imprime depois que a função volta) e sai ao fechar o prontuário
}

// ------------------------------------------------ Configuração e Studios
function prConfig() {
  if (!PR.pode) return "";
  return `<form class="painel" id="fPrDados"><h3>Prontuário: seus dados profissionais</h3><p class="mut" style="margin-top:-6px">Saem em cada registro que você escrever.</p><div class="duas"><div class="campo"><label for="prNome">Nome completo</label><input id="prNome" value="${esc(PR.nome)}" maxlength="80" required></div>
    <div class="campo"><label for="prReg">Conselho e número</label><input id="prReg" value="${esc(PR.registro)}" maxlength="40" placeholder="CREFITO-2 12345-F" required></div></div><button class="btn p">Salvar dados profissionais</button></form>
    ${PR.responsavel ? `<div class="painel"><h3>Quem lê e escreve no prontuário</h3><p class="mut" style="margin-top:-6px">Só você define. Quem não está autorizado usa a agenda sem ver o prontuário. A equipe Nervia não tem acesso pelo sistema.</p>${PR.equipe.length ? PR.equipe.map(x => `<div class="lin"><div class="q"><b>${esc(x.nome || x.email)}</b><div>${esc(x.email)}</div></div><span class="tag ${x.pode ? "realizado" : ""}">${x.pode ? "lê e escreve" : "sem acesso"}</span><button class="btn sec p" data-pracesso="${esc(x.email)}" data-incluir="${x.pode ? "" : "1"}">${x.pode ? "Retirar" : "Autorizar"}</button></div>`).join("") : '<p class="mut" style="margin:0">Só o seu login usa este studio.</p>'}</div>` : ""}`;
}
function prStudios() {
  return `<div class="painel"><h3>Prontuário</h3>${PR.quem ? `<p style="margin:0">Responsável: <b>${esc(PR.quem)}</b>. Só essa pessoa autoriza outras; a equipe Nervia não lê o prontuário.</p>`
    : `<p class="mut">Desligado. Para ligar, indique o login da pessoa responsável (tem de já ter acesso a este studio). A partir daí só ela autoriza outras pessoas, e a equipe Nervia não lê. Com pacientes reais, só depois do termo de guarda dos dados assinado.</p>
      <form id="fPrResp" class="cab" style="margin:0"><input id="prResp" type="email" required placeholder="e-mail da pessoa responsável" aria-label="E-mail da pessoa responsável" style="flex:1 1 220px;width:auto"><button class="btn p">Ligar o prontuário</button></form>`}</div>`;
}

document.addEventListener("click", async e => {
  const b = e.target.closest("button"); if (!b) return; const d = b.dataset;
  if (d.pracesso) { if (confirm(d.incluir ? `Autorizar ${d.pracesso} a ler e escrever em todos os prontuários do studio?` : `Retirar o acesso de ${d.pracesso} ao prontuário?`)) fazer(async () => { await rpc("std_pront_acesso_salvar", { p_studio: ST.id, p_email: d.pracesso, p_incluir: !!d.incluir }); return d.incluir ? "Acesso ao prontuário liberado." : "Acesso ao prontuário retirado."; }, b); return; }
  if (!d.pr) return;
  if (d.pr === "imprimir") { b.disabled = true; try { await prImprimir(); } catch (er) { aviso(er.message, "erro"); } b.disabled = false; return; }
  if (!prPodeSair()) return;
  if (d.pr === "voltar") { prFechar(); desenhar(); }
  else if (d.pr === "cancelar") { FORM = null; $("prForm").innerHTML = ""; }
  else if (d.pr === "abrir") { b.disabled = true; try { await prAbrir(Number(d.al), d.tipo, d.em); $("dlg").close(); } catch (er) { $("dMsg").innerHTML = `<div class="msg erro">${esc(er.message)}</div>`; b.disabled = false; } }
  else prForm(d.pr, d.de ? Number(d.de) : null);
});
document.addEventListener("submit", e => {
  const id = e.target.id; if (!["fPron", "fPrDados", "fPrResp"].includes(id)) return;
  e.preventDefault();
  if (id === "fPron") fazer(prSalvar, e.submitter);
  if (id === "fPrDados") fazer(async () => { await rpc("std_pront_meus_dados", { p_studio: ST.id, p_nome: $("prNome").value, p_registro: $("prReg").value }); return "Dados profissionais salvos."; }, e.submitter);
  if (id === "fPrResp") { const m = $("prResp").value; if (confirm(`Ligar o prontuário com ${m} como responsável?\n\nSó essa pessoa poderá autorizar outras. A equipe Nervia não poderá trocar a responsável depois.`)) fazer(async () => { await rpc("std_pront_acesso_salvar", { p_studio: ST.id, p_email: m, p_incluir: true }); return "Prontuário ligado."; }, e.submitter); }
});
