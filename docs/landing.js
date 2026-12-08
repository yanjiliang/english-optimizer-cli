import { initDemo } from "./demo.js";
import { initReleases } from "./release.js";

const languageKey = "umic-landing-language";
const languageButtons = [...document.querySelectorAll("[data-lang]")];
const localized = [...document.querySelectorAll("[data-en]")].map((element) => ({
  element,
  zh: element.textContent,
  en: element.dataset.en,
}));

function initialLanguage() {
  try {
    const stored = localStorage.getItem(languageKey);
    if (stored === "zh" || stored === "en") return stored;
  } catch {
    // Language switching also works when storage is unavailable.
  }
  return (navigator.language || "").toLowerCase().startsWith("zh") ? "zh" : "en";
}

let language = initialLanguage();
const getLanguage = () => language;
const renderDemo = initDemo(document.querySelector("#examples"), { getLanguage });
const renderReleases = initReleases(document, { getLanguage });

function renderLanguage(nextLanguage) {
  language = nextLanguage;
  document.documentElement.lang = language === "zh" ? "zh-CN" : "en";
  document.title = language === "zh" ? "UMic · 语音转英文" : "UMic · Voice to English";
  for (const { element, ...translations } of localized) {
    element.textContent = translations[language];
  }
  for (const button of languageButtons) {
    button.setAttribute("aria-pressed", String(button.dataset.lang === language));
  }
  renderDemo();
  renderReleases();
}

for (const button of languageButtons) {
  button.addEventListener("click", () => {
    const nextLanguage = button.dataset.lang;
    try {
      localStorage.setItem(languageKey, nextLanguage);
    } catch {
      // The current page can still change language.
    }
    renderLanguage(nextLanguage);
  });
}

renderLanguage(language);
