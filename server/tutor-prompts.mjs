import catalog from '../shared/tutor-prompts.json' with {type:'json'};

export function tutorPrompt(key, language) {
  const text = catalog[key]?.[language];
  if (typeof text !== 'string' || !text) throw Error('Missing tutor prompt: ' + key);
  return text;
}

// Only prose descriptions are replaced; schemas, properties and authorization are unchanged.
function localizeSchema(schema, language, field) {
  if (Array.isArray(schema)) return schema.map(value => localizeSchema(value, language));
  if (schema === null || typeof schema !== 'object') return schema;
  return Object.fromEntries(Object.entries(schema).map(([key, value]) => [key,
    key === 'description' ? tutorPrompt(field === 'place' ? 'tool.place' : 'field.' + field, language)
      : localizeSchema(value, language, key)
  ]));
}

export function localizedTutorTools(tools, language) {
  return tools.map(tool => {
    const f = tool.function;
    return {...tool, function:{...f, description:tutorPrompt('tool.' + f.name, language),
      parameters:localizeSchema(f.parameters, language)}};
  });
}
