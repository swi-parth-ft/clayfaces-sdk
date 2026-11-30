export interface ClayfacesRecipe {
  skin: number;
  shade: number;
  values: Record<string, number>;
}
export interface ClayfacesField {
  id: string;
  section: string;
  category: string;
  name: string;
  kind: string;
  initial: number;
  options: { name: string; value: number }[];
}
export interface ClayfacesCharacter {
  fields: ClayfacesField[];
  palette: {
    skinNames: string[];
    skin: number[][][];
    swatches: Record<string, unknown>;
  };
  actions: { id: string; name: string }[];
  channels: string[];
  play(id: string): Promise<void>;
  setAppearance(
    value: Partial<ClayfacesRecipe>,
  ): Promise<ClayfacesRecipe | undefined>;
  getAppearance(): ClayfacesRecipe;
  setExpression(weights: Record<string, number> | null): void;
  resetCamera(): void;
  dispose(): void;
}
export function createClayfaces(
  host: HTMLElement,
  options?: {
    /** Asset directory with a trailing slash, relative to character.js or absolute. */
    assets?: string | URL;
    appearance?: Partial<ClayfacesRecipe>;
    idle?: boolean;
  },
): Promise<ClayfacesCharacter>;
