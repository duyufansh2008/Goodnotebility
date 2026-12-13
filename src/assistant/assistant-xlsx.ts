import {tr} from '../locales/i18n';
import JSZip from 'jszip';
import {download} from '../documents/documents';
import type {Rows} from '../../shared/assistant-artifacts';

const xml=(s:string)=>s.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');
export async function saveWorkbook(name:string,rows:Rows){
  const zip=new JSZip(),ns='http://schemas.openxmlformats.org';
  const rel=ns+'/officeDocument/2006/relationships';
  const relationships=(type:string,target:string)=>'<Relationships xmlns="'+ns+'/package/2006/relationships"><Relationship Id="rId1" Type="'+rel+'/'+type+'" Target="'+target+'"/></Relationships>';
  zip.file('[Content_Types].xml','<Types xmlns="'+ns+'/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>');
  zip.file('_rels/.rels',relationships('officeDocument','xl/workbook.xml'));
  zip.file('xl/_rels/workbook.xml.rels',relationships('worksheet','worksheets/sheet1.xml'));
  const sheetNS=ns+'/spreadsheetml/2006/main';
  zip.file('xl/workbook.xml','<workbook xmlns="'+sheetNS+'" xmlns:r="'+rel+'"><sheets><sheet name="'+tr('工作表')+'" sheetId="1" r:id="rId1"/></sheets></workbook>');
  const data=rows.map((row,i)=>'<row r="'+(i+1)+'">'+row.map((cell,j)=>{
    const ref=String.fromCharCode(65+j)+(i+1);
    return typeof cell==='number'?'<c r="'+ref+'"><v>'+cell+'</v></c>':
      '<c r="'+ref+'" t="inlineStr"><is><t xml:space="preserve">'+xml(cell)+'</t></is></c>';
  }).join('')+'</row>').join('');
  zip.file('xl/worksheets/sheet1.xml','<worksheet xmlns="'+sheetNS+'"><cols><col min="1" max="12" width="22" customWidth="1"/></cols><sheetData>'+data+'</sheetData></worksheet>');
  download(await zip.generateAsync({type:'blob',compression:'DEFLATE',mimeType:'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'}),name);
}
