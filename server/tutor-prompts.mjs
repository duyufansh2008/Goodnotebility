import catalog from '../shared/tutor-prompts.json' with {type:'json'};

// Callers select a closed, negotiated locale. Only these bundled literals enter system messages.
export function tutorPrompt(key, language) {
  const text = catalog[key]?.[language];
  if (typeof text !== 'string' || !text) throw Error('Missing tutor prompt: ' + key);
  return text;
}

// Definitions and allowed operations are selected first. Translate prose only, never the protocol.
export function localizedTutorTools(tools, language) {
  return tools.map(tool => {
    const f = tool.function, props = f.parameters.properties;
    const parameters = props.place ? {...f.parameters, properties:{...props,
      place:{...props.place, description:tutorPrompt('tool.place', language)}}} : f.parameters;
    return {...tool, function:{...f, description:tutorPrompt('tool.' + f.name, language), parameters}};
  });
}
