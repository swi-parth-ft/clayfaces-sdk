import { createClayfaces } from "./character.js";
const el = (id) => document.getElementById(id),
  status = el("message");
const addOption = (select, label, value) =>
  select.add(new Option(label, String(value)));
let kit,
  recipe,
  serial = 0;
function message(error) {
  status.textContent = error instanceof Error ? error.message : error;
}
async function renderLook(value) {
  const token = ++serial;
  message("Updating character…");
  try {
    const result = await kit.setAppearance(value);
    if (token !== serial || !result) return;
    recipe = result;
    try {
      localStorage.setItem("clayfaces.look", JSON.stringify(result));
    } catch {}
    message("Ready");
  } catch (error) {
    if (token === serial) {
      recipe = kit.getAppearance();
      fields();
      message(error);
    }
  }
}
function labeled(title, control, parent) {
  const label = document.createElement("label");
  label.append(document.createTextNode(title), control);
  parent.append(label);
}
function fields() {
  const parent = el("fields");
  parent.replaceChildren();
  const category = el("category").value;
  if (category === "Skin") {
    const tones = document.createElement("select");
    kit.palette.skinNames.forEach((name, i) => addOption(tones, name, i));
    tones.value = recipe.skin;
    tones.onchange = () => renderLook({ ...recipe, skin: Number(tones.value) });
    labeled("Skin tone", tones, parent);
    const shade = document.createElement("input");
    Object.assign(shade, {
      type: "range",
      min: -1,
      max: 1,
      step: 0.01,
      value: recipe.shade,
    });
    shade.onchange = () =>
      renderLook({ ...recipe, shade: Number(shade.value) });
    labeled("Skin shade", shade, parent);
  }
  let section;
  for (const f of kit.fields.filter((x) => x.category === category)) {
    if (section !== f.section) {
      const title = document.createElement("h4");
      title.textContent = section = f.section;
      parent.append(title);
    }
    const current = recipe.values[f.id] ?? f.initial;
    let c;
    if (f.kind === "Float") {
      c = document.createElement("input");
      Object.assign(c, {
        type: "range",
        min: -1,
        max: 1,
        step: 0.01,
        value: current,
      });
    } else if (f.kind === "Bool") {
      c = document.createElement("input");
      c.type = "checkbox";
      c.checked = !!current;
    } else {
      c = document.createElement("select");
      f.options.forEach((o) => addOption(c, o.name, o.value));
      c.value = current;
    }
    c.dataset.field = f.id;
    c.onchange = () => {
      const value = Number(f.kind === "Bool" ? c.checked : c.value);
      recipe = { ...recipe, values: { ...recipe.values, [f.id]: value } };
      renderLook(recipe);
    };
    labeled(f.name, c, parent);
  }
}
async function start() {
  let initial = {};
  try {
    initial = JSON.parse(localStorage.getItem("clayfaces.look") ?? "{}");
  } catch {}
  try {
    kit = await createClayfaces(el("stage"), { appearance: initial });
  } catch (error) {
    if (!Object.keys(initial ?? {}).length) throw error;
    kit = await createClayfaces(el("stage"));
  }
  recipe = kit.getAppearance();
  kit.actions.forEach((a) => addOption(el("action"), a.name, a.id));
  new Set(kit.fields.map((f) => f.category)).forEach((c) =>
    addOption(el("category"), c, c),
  );
  const weights = {};
  for (const name of kit.channels) {
    const slider = document.createElement("input");
    Object.assign(slider, {
      type: "range",
      min: 0,
      max: 1,
      step: 0.01,
      value: 0,
    });
    slider.oninput = () => {
      weights[name] = Number(slider.value);
      kit.setExpression(weights);
    };
    labeled(name, slider, el("expression"));
  }
  el("relax").onclick = () => {
    for (const s of el("expression").querySelectorAll("input")) s.value = 0;
    for (const k of Object.keys(weights)) delete weights[k];
    kit.setExpression(null);
  };
  fields();
  message("Ready");
  el("category").onchange = fields;
  el("front").onclick = () => kit.resetCamera();
  el("play").onclick = async () => {
    message("Loading performance…");
    try {
      await kit.play(el("action").value);
      message("Playing " + el("action").selectedOptions[0].text);
    } catch (e) {
      message(e);
    }
  };
  el("save").onclick = () => {
    const url = URL.createObjectURL(
      new Blob([JSON.stringify(kit.getAppearance(), null, 2)], {
        type: "application/json",
      }),
    );
    const a = document.createElement("a");
    a.href = url;
    a.download = "clayfaces-look.json";
    a.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  };
  el("load").onclick = () => el("file").click();
  el("file").onchange = async () => {
    try {
      const f = el("file").files[0];
      if (!f) return;
      await renderLook(JSON.parse(await f.text()));
      fields();
    } catch (e) {
      message(e);
    } finally {
      el("file").value = "";
    }
  };
}
start().catch(message);
