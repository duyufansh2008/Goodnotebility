// Persisted text shape and colour constraint. Backup validation runs without a renderer.
export type TextItem = {id:string; tool:'text'; x:number; y:number; width:number; size:number; color:string; text:string; rotation?:number; milesExercise?:string};
export const validColor=(v:unknown):v is string=>typeof v==='string' && /^#[0-9a-f]{6}$/i.test(v);
