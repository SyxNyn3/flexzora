import React from 'react';
import { Facebook, Instagram } from 'lucide-react';

/**
 * Public social row shared by the landing footer and the /waitlist footer.
 * Both surfaces are dark-themed, so colors are fixed zinc/amber rather than
 * theme tokens — same treatment as the landing footer itself.
 */
export const SOCIAL_LINKS = {
  instagram: 'https://www.instagram.com/flexzora.pro/',
  facebookPage: 'https://www.facebook.com/profile.php?id=100079589241922',
  crewGroup: 'https://www.facebook.com/groups/2203040343940325',
} as const;

const SocialLinks: React.FC<{ className?: string }> = ({ className = '' }) => (
  <div className={`flex flex-wrap items-center justify-center gap-x-6 gap-y-2 text-sm ${className}`}>
    <a
      href={SOCIAL_LINKS.instagram}
      target="_blank"
      rel="noreferrer"
      className="inline-flex items-center gap-1.5 text-zinc-500 transition-colors hover:text-white"
    >
      <Instagram className="h-4 w-4" />
      Instagram
    </a>
    <a
      href={SOCIAL_LINKS.facebookPage}
      target="_blank"
      rel="noreferrer"
      className="inline-flex items-center gap-1.5 text-zinc-500 transition-colors hover:text-white"
    >
      <Facebook className="h-4 w-4" />
      Facebook
    </a>
    <a
      href={SOCIAL_LINKS.crewGroup}
      target="_blank"
      rel="noreferrer"
      className="text-zinc-500 transition-colors hover:text-white"
    >
      Join the Flexzora Crew group
    </a>
  </div>
);

export default SocialLinks;
