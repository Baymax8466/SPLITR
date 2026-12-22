export type PasswordRequirements = {
  minLength: boolean;
  uppercase: boolean;
  number: boolean;
  special: boolean;
};

export function getPasswordRequirements(password: string): PasswordRequirements {
  return {
    minLength: password.length >= 8,
    uppercase: /[A-Z]/.test(password),
    number: /[0-9]/.test(password),
    special: /[!@#$%^&*]/.test(password),
  };
}

export function isStrongPassword(password: string): boolean {
  return Object.values(getPasswordRequirements(password)).every(Boolean);
}

export function getPasswordStrength(password: string): 'Weak' | 'Medium' | 'Strong' {
  const met = Object.values(getPasswordRequirements(password)).filter(Boolean).length;
  return met === 4 ? 'Strong' : met >= 2 ? 'Medium' : 'Weak';
}
