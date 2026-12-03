import {readFile} from "node:fs/promises";

const authFile = "/Volumes/repository/github/GLory/auth.md";
const chrome = "com.google.Chrome";
const transporter = "com.apple.TransporterApp";

const services = {
  apple: {
    section: "App Store Connect 的账号密码",
    hosts: new Set(["appstoreconnect.apple.com", "idmsa.apple.com", "appleid.apple.com"]),
  },
  googleTest: {
    section: "glory测试服google cloud账号密码",
    expectedEmail: "bytegamesg2025@gmail.com",
    hosts: new Set(["accounts.google.com"]),
  },
  supabaseTest: {
    section: "glory测试服 Supabase Apple ID 登录配置",
    hosts: new Set(["supabase.com"]),
  },
};

function lookup(document, service) {
  const headings = [...document.matchAll(/^#{1,6}[ \t]+([^\r\n]+)$/gm)];
  const matches = headings.filter((heading) => heading[1].trim() === service.section);
  if (matches.length !== 1) {
    throw new Error("对应服务的凭据标题缺失或重复");
  }
  const start = matches[0];
  const index = headings.indexOf(start);
  const lines = document.slice(start.index + start[0].length, headings[index + 1]?.index)
    .split(/\r?\n/).map((line) => line.trim()).filter(Boolean);
  const labelledEmail = lines.find((line) => /^(邮箱|账号|email|username|id)\s*[:：]/i.test(line));
  const email = labelledEmail?.replace(/^[^:：]+[:：]\s*/, "") ??
    lines.find((line) => /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(line));
  const labelledPassword = lines.find((line) => /^(密码|password|pw)\s*[:：]/i.test(line));
  const password = labelledPassword?.replace(/^[^:：]+[:：]\s*/, "") ??
    (lines[0] === email ? lines[1] : undefined);
  if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || !password ||
      (service.expectedEmail && email.toLowerCase() !== service.expectedEmail)) {
    throw new Error("对应服务的登录凭据缺失，或与测试账号不匹配");
  }
  return {email, password};
}

export async function checkLoginSources() {
  const document = await readFile(authFile, "utf8");
  return Object.fromEntries(Object.entries(services).map(([name, service]) => {
    try {
      lookup(document, service);
      return [name, true];
    } catch {
      return [name, false];
    }
  }));
}

function verifyLocation(lines, app, service, name) {
  if (app === transporter && name === "apple") return;
  if (app !== chrome) throw new Error("登录工具只接受指定的桌面应用");
  // Only consider the browser window URL, not links or page text.
  const raw = lines.slice(0, 4).map((line) => line.match(/\bURL: ([^,\s]+)/)?.[1]).find(Boolean);
  if (!raw) throw new Error("无法核对当前 Chrome 窗口的登录地址");
  const url = new URL(raw.includes("://") ? raw : "https://" + raw);
  const appleConsole = url.hostname === "appstoreconnect.apple.com";
  const supabase = url.hostname === "supabase.com";
  if (url.protocol !== "https:" || url.username || url.password || url.port ||
      !service.hosts.has(url.hostname) ||
      (appleConsole && !/^\/login(?:\/|$)/.test(url.pathname)) ||
      (supabase && !/^\/dashboard\/sign-in(?:\/|$)/.test(url.pathname))) {
    throw new Error("当前窗口地址与选定服务的登录入口不符");
  }
}

export async function fillLoginField(sky, {name, app, field, elementIndex}) {
  const service = Object.hasOwn(services, name) ? services[name] : undefined;
  if (!service || !["email", "password"].includes(field) ||
      !Number.isInteger(elementIndex) || elementIndex < 0) {
    throw new Error("无效的服务或登录字段");
  }
  const {email, password} = lookup(await readFile(authFile, "utf8"), service);
  const state = await sky.get_app_state({app, disableDiff: true});
  const lines = state.text.split("\n");
  verifyLocation(lines, app, service, name);
  const target = lines.find((line) => line.trimStart().startsWith(elementIndex + " "));
  const expectedRole = field === "password"
    ? /安全文本|secure text|password|密码/i
    : /邮箱|邮件|电话|账号|账户|username|email|apple account|apple id/i;
  if (!target || !/文本栏|输入|text field/i.test(target) || !expectedRole.test(target) ||
      /\bdisabled\b|不可用/.test(target)) {
    throw new Error("登录界面已变化，请重新获取字段索引");
  }
  if (field === "password" && !lines.some((line) => line.toLowerCase().includes(email.toLowerCase()))) {
    throw new Error("当前界面未显示与凭据匹配的账号，先核对账号");
  }
  await sky.set_value({app, element_index: elementIndex, value: field === "email" ? email : password});
}
