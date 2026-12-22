import type { APIRoute } from "astro"
import { url } from "@/lib/site"

const pages = ["", "descargar/", "novedades/", "privacidad/"]

export const GET: APIRoute = ({ site }) => {
  const entries = pages.map(page => `  <url><loc>${new URL(url(page), site).href}</loc></url>`).join("\n")
  return new Response(`<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${entries}\n</urlset>\n`, {
    headers: { "Content-Type": "application/xml" },
  })
}
