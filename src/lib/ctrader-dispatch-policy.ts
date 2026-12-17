export function shouldSkipOpen(createdAt: string, activatedAt: string, sourceIsOpen: boolean, now: number) {
  return !sourceIsOpen || Date.parse(createdAt) < Date.parse(activatedAt) || now - Date.parse(createdAt) > 5000
}
export function mappedCloseIsSafe(mappedId: number | null, brokerId: number) {
  return mappedId !== null && Number.isSafeInteger(mappedId) && mappedId > 0 && mappedId === brokerId
}
