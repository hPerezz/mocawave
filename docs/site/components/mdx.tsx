import defaultMdxComponents from 'fumadocs-ui/mdx';
import { Etapas, Fluxo, IndiceTools, Numeros, Selos } from './produto';
import type { MDXComponents } from 'mdx/types';

export function getMDXComponents(components?: MDXComponents) {
  return {
    ...defaultMdxComponents,
    Etapas,
    Fluxo,
    IndiceTools,
    Numeros,
    Selos,
    ...components,
  } satisfies MDXComponents;
}

export const useMDXComponents = getMDXComponents;

declare global {
  type MDXProvidedComponents = ReturnType<typeof getMDXComponents>;
}
