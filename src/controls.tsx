// Share the same interaction primitives in both modes. The plain controls
// never mount a glass view, portal surface, switch runtime or sweep.
import {Children,cloneElement,type ReactElement,type ReactNode} from 'react';
import {Button as BaseButton} from '@ui-sdk/react/button';
import {Input,InputGroup,InputClear} from '@ui-sdk/react/input';
import {Select,SelectLabel,SelectTrigger,SelectValue,SelectContent,SelectList,SelectItem} from '@ui-sdk/react/select';
import {AlertDialogBackdrop,AlertDialogContent} from '@ui-sdk/react/alert-dialog';
import {GlassButton,type GlassButtonProps} from './components/liquid-glass/glass-button';
import {GlassSelect,type GlassSelectProps} from './components/liquid-glass/glass-select';
import {GlassInput,type GlassInputProps} from './components/liquid-glass/glass-input';
import {GlassDialogContent} from './components/liquid-glass/glass-dialog';
import {Switch as GlassSwitch,type SwitchProps} from './components/liquid-glass/controls/Switch';
import {powerSaving} from './power';

function PlainButton({children,asChild,icon,iconPosition,size,pull,material,className='',...props}:GlassButtonProps){
  const classes='plain-button '+className;
  if(asChild){
    const child=Children.only(children) as ReactElement<{className?:string}>;
    return cloneElement(child,{className:classes+' '+(child.props.className??'')});
  }
  return <BaseButton className={classes} type="button" {...props}>
    {iconPosition!=='end' && icon}{children}{iconPosition==='end' && icon}
  </BaseButton>;
}

function PlainSwitch({label,checked,onChange,disabled,name}:SwitchProps){
  return <label className="plain-switch">
    <span>{label}</span>
    <input type="checkbox" role="switch" checked={checked} disabled={disabled} name={name}
      onChange={e=>onChange?.(e.currentTarget.checked)}/>
  </label>;
}

function PlainSelect({label,options,className='',value,onValueChange,disabled}:GlassSelectProps){
  return <Select value={value} onValueChange={v=>onValueChange?.(v as string|null)} disabled={disabled}>
    <div className={'plain-select '+className}>
      <SelectLabel>{label}</SelectLabel>
      <SelectTrigger><SelectValue/><svg aria-hidden="true" width="16" height="16" viewBox="0 0 16 16">
        <path d="m4 6 4 4 4-4" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round"/>
      </svg></SelectTrigger>
    </div>
    <SelectContent className="plain-options" sideOffset={6}>
      <SelectList>{options.map(o=><SelectItem key={o.value} value={o.value} disabled={o.disabled}>{o.label}</SelectItem>)}</SelectList>
    </SelectContent>
  </Select>;
}

function PlainInput({size,clearLabel,className='',...props}:GlassInputProps){
  return <InputGroup className={'plain-input '+className}>
    <Input {...props}/>
    <InputClear aria-label={clearLabel}>×</InputClear>
  </InputGroup>;
}

function PlainAlert({children,className=''}:{children?:ReactNode;className?:string}){
  return <>
    <AlertDialogBackdrop className="plain-dim"/>
    <AlertDialogContent className={'plain-alert '+className}>{children}</AlertDialogContent>
  </>;
}

export const Button=powerSaving ? PlainButton : GlassButton;
export const Choice=powerSaving ? PlainSelect : GlassSelect;
export const Switch=powerSaving ? PlainSwitch : GlassSwitch;
export const TextInput=powerSaving ? PlainInput : GlassInput;
export const AlertContent=powerSaving ? PlainAlert : GlassDialogContent;
