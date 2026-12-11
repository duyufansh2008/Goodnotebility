const ink='#243952',blue='#2463aa';
const axes=[
  {color:ink,points:[[56,318],[584,318]]},
  {color:ink,points:[[56,318],[56,58]]},
];

const validText=(value,max)=>typeof value==='string' && value.trim().length>0 &&
  value.length<=max && !/[\u0000-\u001f\u007f]/.test(value);
const validSpec=(value,keys)=>value && typeof value==='object' &&
  Object.keys(value).length===keys.length && keys.every(key=>Object.hasOwn(value,key));

// The model provides data or labels. Only these templates choose paths, placement and colors.
export function educationalDiagram(spec){
  switch(spec?.layout){
    case 'line': return chart(spec);
    case 'geometry': return geometry(spec);
    case 'flow': return flow(spec);
    default: throw Error('Unsupported educational diagram');
  }
}

function chart(spec){
  const {values,xLabel,yLabel}=spec;
  if(!validSpec(spec,['layout','values','xLabel','yLabel']) || !Array.isArray(values) ||
    values.length<2 || values.length>24 || !values.every(value=>Number.isFinite(value) && Math.abs(value)<=1e9) ||
    !validText(xLabel,32) || !validText(yLabel,32))throw Error('Invalid chart data');

  const low=Math.min(...values), high=Math.max(...values), span=high-low;
  const format=value=>new Intl.NumberFormat('en',{maximumSignificantDigits:5}).format(value);
  const points=values.map((value,index)=>[
    56+528*index/(values.length-1),
    span?306-222*(value-low)/span:195,
  ]);
  const labels=[{x:56,y:34,text:yLabel},{x:440,y:350,text:xLabel}];
  if(span)labels.push({x:62,y:72,text:format(high)},{x:62,y:290,text:format(low)});
  else labels.push({x:62,y:179,text:format(low)});
  return {lines:[...axes,{color:blue,points}],labels};
}

function geometry(spec){
  if(!validSpec(spec,['layout','shape','label']) || !validText(spec.label,64))throw Error('Invalid geometry data');
  let points;
  switch(spec.shape){
    case 'triangle': points=[[164,302],[320,87],[476,302],[164,302]];break;
    case 'rectangle': points=[[182,109],[458,109],[458,299],[182,299],[182,109]];break;
    case 'circle': points=Array.from({length:65},(_,i)=>[320+112*Math.cos(i*Math.PI/32),200+112*Math.sin(i*Math.PI/32)]);break;
    default: throw Error('Unsupported geometry shape');
  }
  return {lines:[{color:blue,points}],labels:[{x:172,y:355,text:spec.label}]};
}

function flow(spec){
  const {steps}=spec;
  if(!validSpec(spec,['layout','steps']) || !Array.isArray(steps) || steps.length<2 || steps.length>5 ||
    !steps.every(step=>validText(step,40)))throw Error('Invalid flow diagram');

  const lines=[], labels=[];
  for(const [i,step] of steps.entries()){
    const y=34+69*i;
    lines.push({color:blue,points:[[139,y],[501,y],[501,y+43],[139,y+43],[139,y]]});
    labels.push({x:157,y:y+22,text:step});
    if(i<steps.length-1)lines.push({color:ink,points:[[320,y+43],[320,y+67],[314,y+60],[320,y+67],[326,y+60]]});
  }
  return {lines,labels};
}
