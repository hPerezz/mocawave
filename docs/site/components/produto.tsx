import Link from 'next/link';
import resumo from '@/dados/resumo.json';

const quadro = 'not-prose my-6 rounded-xl border bg-fd-card text-fd-card-foreground';

const ETAPAS = [
  { nome: 'Juntar', texto: 'Ver tudo em um lugar, sem mover arquivos.', href: '/docs/organizar/biblioteca' },
  { nome: 'Entender', texto: 'Saber o que cada faixa é e onde funciona.', href: '/docs/entender/analyze' },
  { nome: 'Montar', texto: 'Combinar playlists em um set com começo, meio e fim.', href: '/docs/montar/sets' },
  { nome: 'Levar', texto: 'Abrir pronto no programa de DJ, com os cues.', href: '/docs/montar/exportar' },
];

/** As quatro etapas do produto, cada uma com a sua página. */
export function Etapas() {
  return (
    <ol className="not-prose my-6 grid list-none gap-3 p-0 sm:grid-cols-2 lg:grid-cols-4">
      {ETAPAS.map((etapa, i) => (
        <li key={etapa.nome}>
          <Link href={etapa.href} className="block h-full rounded-xl border bg-fd-card p-4 transition-colors hover:bg-fd-accent">
            <span className="text-sm text-fd-primary">{i + 1}</span>
            <span className="mt-1 block text-lg font-semibold">{etapa.nome}</span>
            <span className="mt-1 block text-sm text-fd-muted-foreground">{etapa.texto}</span>
          </Link>
        </li>
      ))}
    </ol>
  );
}

/** Uma sequência, na ordem em que acontece. */
export function Fluxo({ passos }: { passos: { titulo: string; texto: string }[] }) {
  return (
    <ol className={`${quadro} list-none p-5`}>
      {passos.map((passo, i) => (
        <li key={passo.titulo} className="relative flex gap-4 pb-5 last:pb-0">
          {i < passos.length - 1 && <span aria-hidden className="absolute bottom-0 left-[5px] top-4 w-px bg-fd-border" />}
          <span aria-hidden className="mt-1.5 size-[11px] shrink-0 rounded-full border-2 border-fd-primary bg-fd-card" />
          <span>
            <span className="block font-medium">{passo.titulo}</span>
            <span className="block text-sm text-fd-muted-foreground">{passo.texto}</span>
          </span>
        </li>
      ))}
    </ol>
  );
}

export function Numeros({ itens }: { itens: { valor: string; nome: string }[] }) {
  return (
    <dl className={`${quadro} grid gap-5 p-5 sm:grid-cols-3`}>
      {itens.map((item) => (
        <div key={item.nome} className="flex flex-col-reverse justify-end">
          <dt className="text-sm text-fd-muted-foreground">{item.nome}</dt>
          <dd className="text-2xl font-semibold tabular-nums">{item.valor}</dd>
        </div>
      ))}
    </dl>
  );
}

const SELOS = {
  le: ['Só lê', 'text-fd-muted-foreground'],
  altera: ['Altera', 'border-fd-primary/40 text-fd-primary'],
  substitui: ['Pode substituir ou apagar', 'border-orange-600/40 text-orange-700 dark:text-orange-300'],
  fora: ['Usa a internet', 'text-fd-muted-foreground'],
  fechado: ['Com o app fechado', 'text-fd-muted-foreground'],
} as const;

export function Selos({ tem }: { tem: string[] }) {
  return (
    <span className="not-prose inline-flex flex-wrap gap-1.5">
      {(tem as (keyof typeof SELOS)[]).map((selo) => (
        <span key={selo} className={`rounded-full border px-2.5 py-0.5 text-xs font-medium ${SELOS[selo][1]}`}>
          {SELOS[selo][0]}
        </span>
      ))}
    </span>
  );
}

export function IndiceTools() {
  return (
    <>
      <Numeros
        itens={[
          { valor: String(resumo.total), nome: 'tools ao todo' },
          { valor: String(resumo.so_leem), nome: 'só leem' },
          { valor: String(resumo.app_fechado), nome: 'funcionam com o app fechado' },
        ]}
      />
      <div className="not-prose my-6 grid gap-3 sm:grid-cols-2">
        {resumo.grupos.map((grupo) => (
          <Link key={grupo.id} href={`/docs/tools/${grupo.id}`} className="rounded-xl border bg-fd-card p-4 transition-colors hover:bg-fd-accent">
            <span className="flex justify-between gap-3 font-medium">
              {grupo.titulo}
              <span className="tabular-nums text-fd-muted-foreground">{grupo.quantas}</span>
            </span>
            <span className="mt-1 block text-sm text-fd-muted-foreground">{grupo.descricao}</span>
          </Link>
        ))}
      </div>
    </>
  );
}
