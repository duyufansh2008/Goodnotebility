<script lang="ts">
  let {name}:{name:string}=$props();
  const paths:Record<string,string>={
    home:'M3 11 12 3l9 8v9a1 1 0 0 1-1 1h-5v-7H9v7H4a1 1 0 0 1-1-1Z',
    lasso:'M7 17c-2.3 1-2.5 3.6-.6 4 1.8.4 3.1-1.7 1-3.9C5 14.7 2.8 14 3 10.5 3.3 6.8 8 4 13 4c4.3 0 8 2.3 8 5.8 0 3.7-4.8 6.7-11 6.7-1.2 0-2.2-.3-3-.7',
    select:'m5 3 14 10-7 1.2L9 21 5 3Z',plus:'M5 12h14M12 5v14',minus:'M5 12h14',
    rotate:'M4 4v6h6M4.5 10A8 8 0 1 1 6 18',
    trash:'M4 7h16m-13 0 1 14h8l1-14M9 7V4h6v3M10 10v7m4-7v7',
    search:'M16.5 16.5 21 21M18 10.5a7.5 7.5 0 1 1-15 0 7.5 7.5 0 0 1 15 0Z',
    assist:'m12 3 2.1 6.9L21 12l-6.9 2.1L12 21l-2.1-6.9L3 12l6.9-2.1Z',
    photo:'M3 4h18v16H3zM4 17l5-5 4 4 3-3 5 4M15.5 8.5h.01',file:'M8 3h7l5 5v13H5V3h3zm6 0v6h6M9 14h7m-7 3h5',text:'M3 5h13M9.5 5v15M6.5 20h6M15 10h7m-3.5 0v10',back:'m14 5-7 7 7 7',palette:'M12 3a9 9 0 1 0 0 18h1.2a2.4 2.4 0 0 0 1.4-4.3c-.8-.6-.5-2 .6-2h2A4 4 0 0 0 21 11c0-4.4-4.2-8-9-8ZM7 10h.1m3-3h.1m4 0h.1m3 3h.1',
    pencil:'m4 20 4.6-1 12-12a2.3 2.3 0 0 0-3.3-3.3l-12 12L4 20Zm2-4.5 2.8 2.8M15.3 6l3 3',
    eraser:'m4.7 14 9.5-10a2 2 0 0 1 2.8 0l4 4a2 2 0 0 1 0 2.8L12 20H8.8l-4.1-3.3a2 2 0 0 1 0-2.7Zm3.4-3.3 7 6.7M12 20h8',
    marker:'m5 15 2.3 2.3L19.7 5 17 2.5 5 15Zm0 0-1 4 3.3-1.7M4 21h11M13.5 6.5l2.7 2.7',
    undo:'m8 5-5 5 5 5M3.5 10H14a6 6 0 0 1 0 12',redo:'m16 5 5 5-5 5M20.5 10H10a6 6 0 0 0 0 12',
    more:'M5 12h.1M12 12h.1M19 12h.1',close:'m6 6 12 12M18 6 6 18',
    paste:'M8 5H5v16h14V5h-3M9 3h6v4H9zM8 12h8m-8 4h6',
    upload:'M12 16V3m-4 4 4-4 4 4M5 15v5h14v-5',download:'M12 3v13m-4-4 4 4 4-4M5 16v4h14v-4',
    settings:'M10 3h4l.6 2.5 1.5.9 2.5-.8 2 3.5-1.9 1.8v2.2l1.9 1.8-2 3.5-2.5-.8-1.5.9L14 21h-4l-.6-2.5-1.5-.9-2.5.8-2-3.5 1.9-1.8v-2.2L3.4 9.1l2-3.5 2.5.8 1.5-.9L10 3ZM15 12a3 3 0 1 1-6 0 3 3 0 0 1 6 0Z',
    history:'M3 4v5h5M3.5 9a9 9 0 1 1-.3 5M12 7v5l3 2',angle:'M3 18h18M4 18 17 4M10 18a6 6 0 0 0-2-4',
    info:'M12 7v6m0 4h.01M12 2a10 10 0 1 0 .01 0',check:'m4 12 5 5L20 6'
  };
</script>
<svg class="icon" aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width={name==='more'?3.2:1.7} stroke-linecap="round" stroke-linejoin="round"><path d={paths[name]} /></svg>
