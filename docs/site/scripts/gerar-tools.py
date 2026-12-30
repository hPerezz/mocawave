"""Escreve as páginas de tools a partir do código do Mocawave.

    python3 -B scripts/gerar-tools.py [raiz do repositório]

Os nomes, os campos e as permissões vêm de api/src/tools.py. O texto em português vem de dados/tools.pt.json.
Se o código ganhar ou perder uma tool, o script para e diz qual falta.
"""
import json, sys
from pathlib import Path

AQUI = Path(__file__).resolve().parents[1]
MOCAWAVE = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else AQUI.parents[1]
sys.path[:0] = [str(MOCAWAVE / "api/src"), str(MOCAWAVE / "api")]
import tools as codigo  # noqa: E402

TODAS = {t["name"]: t for t in codigo.OUTSIDE + codigo.LOCAL_REKORDBOX}
TIPOS = {"string": "texto", "integer": "número inteiro", "number": "número", "boolean": "sim ou não", "array": "lista", "object": "grupo de campos"}


def limpo(texto):
    for de, para in (("&", "&amp;"), ("{", "&#123;"), ("}", "&#125;"), ("<", "&lt;"), (">", "&gt;"), ("|", "&#124;"), ("\n", " ")):
        texto = texto.replace(de, para)
    return texto


def selos(nome, tool):
    dica = tool.get("annotations") or {}
    achados = ["le" if dica.get("readOnlyHint") else "substitui" if dica.get("destructiveHint") else "altera"]
    if dica.get("openWorldHint"):
        achados.append("fora")
    if nome in codigo.FROM_CLOUD:
        achados.append("fechado")
    return achados


def tipo(campo):
    if campo.get("enum"):
        return " ou ".join(f"`{v}`" for v in campo["enum"])
    return TIPOS.get(campo.get("type"), "texto")


def bloco(nome, resumo, exemplo):
    tool = TODAS[nome]
    campos, precisa = tool["inputSchema"]["properties"], tool["inputSchema"].get("required", [])
    linhas = [f"### {nome}", "", f"<Selos tem={{{json.dumps(selos(nome, tool))}}} />", "", resumo, ""]
    if exemplo:
        linhas += [f"> “{exemplo}”", ""]
    linhas += ["<details>", "<summary>Detalhes técnicos</summary>", "", f"O que a IA lê: {limpo(tool['description'])}", ""]
    if campos:
        linhas += ["| Campo | Tipo | Precisa? | Descrição no código |", "|---|---|---|---|"]
        linhas += [f"| `{c}` | {tipo(v)} | {'sim' if c in precisa else 'não'} | {limpo(v.get('description', '')) or '–'} |" for c, v in campos.items()]
    else:
        linhas.append("Não recebe nada.")
    return "\n".join([*linhas, "", "</details>", ""])


def main():
    dados = json.loads((AQUI / "dados/tools.pt.json").read_text(encoding="utf-8"))["grupos"]
    escritas = [nome for g in dados for nome in g["tools"]]
    falta, sobra = sorted(set(TODAS) - set(escritas)), sorted(set(escritas) - set(TODAS))
    if falta or sobra or len(escritas) != len(set(escritas)):
        sys.exit(f"dados/tools.pt.json não bate com o código. Sem texto: {falta}. Não existem mais: {sobra}.")
    pasta = AQUI / "content/docs/tools"
    pasta.mkdir(parents=True, exist_ok=True)
    for g in dados:
        texto = [f"---\ntitle: {json.dumps(g['titulo'], ensure_ascii=False)}\ndescription: {json.dumps(g['descricao'], ensure_ascii=False)}\n---", "",
                 "{/* Gerada por scripts/gerar-tools.py. Mude dados/tools.pt.json, não esta página. */}", ""]
        texto += [bloco(nome, *dito) for nome, dito in g["tools"].items()]
        (pasta / f"{g['id']}.mdx").write_text("\n".join(texto), encoding="utf-8")
    resumo = {"total": len(TODAS), "todos_os_chats": len(codigo.OUTSIDE), "so_no_mac": len(codigo.LOCAL_REKORDBOX), "app_fechado": len(codigo.FROM_CLOUD),
              "so_leem": sum(1 for n, t in TODAS.items() if "le" in selos(n, t)),
              "grupos": [{"id": g["id"], "titulo": g["titulo"], "descricao": g["descricao"], "quantas": len(g["tools"])} for g in dados]}
    (AQUI / "dados/resumo.json").write_text(json.dumps(resumo, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print({k: v for k, v in resumo.items() if k != "grupos"})


main()
