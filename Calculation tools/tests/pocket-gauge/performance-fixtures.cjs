async function addLight(p,name,rows=[]) {
  await p.click("#add-light");
  for (const [key,value] of Object.entries({name,length:"90",head:"20",body:"18"})) await p.fill("#custom-"+key,value);
  for (const row of rows) {
    await p.click("#add-mode");
    const {additionalStages=[],...first}=row;
    for (const part of [first,...additionalStages]) {
      if (part!==first) await p.locator(".mode-row").last().getByText("Add stage").click();
      for (const [key,value] of Object.entries(part)) {
        const field=p.locator("[data-field="+key+"]").last();
        if (key==="kind") await field.selectOption(value);
        else await field.fill(value);
      }
    }
  }
  await p.click("#custom-dialog [type=submit]");
  return (await p.locator("#models [id^=row-custom]").last().getAttribute("id")).slice(4);
}
const mankerGate = { light: 'e05', profile: 'nichia-nimh', minLumens: '80', minSeconds: 7200,
  excluded: 'medium', solePassingMode: 'high', passingOrdinal: 2 };
// Default domain spans Aurora's first minute through ACE Eco's 556 hours.
const durationExtrema=[60,2001600];
const customGate=[
  {label:"Medium",lumens:"80",hours:"1",minutes:"50",additionalStages:[{lumens:"1.5",hours:"3",minutes:"3"}]},
  {label:"High",lumens:"300",minutes:"2",additionalStages:[{lumens:"80",hours:"2"},{lumens:"1.5",minutes:"30"}]}
];
module.exports={addLight,mankerGate,durationExtrema,customGate};
