'use client';
import SearchDialog from '@/components/search';
import { RootProvider } from 'fumadocs-ui/provider/next';
import { type ReactNode } from 'react';

const translations = {
  'Search(search trigger)': 'Buscar',
  'Search(search dialog)': 'Buscar na documentação',
  'Open Search(search trigger)(aria-label)': 'Abrir a busca',
  'Close Search(search dialog)(aria-label)': 'Fechar a busca',
  'No results found(search dialog)': 'Nada encontrado',
  'Search failed(search dialog)': 'A busca falhou',
  'On this page(table of contents)': 'Nesta página',
  'No Headings(table of contents)': 'Sem títulos',
  'Next Page(pagination)': 'Próxima',
  'Previous Page(pagination)': 'Anterior',
  'Copy Markdown(page actions)': 'Copiar o texto da página',
  'Copied Markdown(page actions)': 'Copiado',
  'Skip to Content(skip link)': 'Ir para o conteúdo',
  'Open Sidebar(aria-label)': 'Abrir o menu',
  'Close Sidebar(aria-label)': 'Fechar o menu',
  'Open Sidebar(sidebar)(aria-label)': 'Abrir o menu',
  'Close Sidebar(sidebar)(aria-label)': 'Fechar o menu',
  'Collapse Sidebar(sidebar)(aria-label)': 'Recolher o menu',
  'Show Sidebar(sidebar)': 'Mostrar o menu',
  'Hide Sidebar(sidebar)': 'Esconder o menu',
  'Light(theme switcher)(aria-label)': 'Claro',
  'Dark(theme switcher)(aria-label)': 'Escuro',
  'System(theme switcher)(aria-label)': 'Do sistema',
  'Page Not Found(404 not found page)': 'Página não encontrada',
  'Back to Home(404 not found page)': 'Voltar ao começo',
  'Copy Anchor Link(heading anchor)(aria-label)': 'Copiar o link deste título',
  'Copied Anchor Link(heading anchor)(aria-label)': 'Link copiado',
};

export function Provider({ children }: { children: ReactNode }) {
  return (
    <RootProvider search={{ SearchDialog }} i18n={{ locale: 'pt-BR', translations }}>
      {children}
    </RootProvider>
  );
}
